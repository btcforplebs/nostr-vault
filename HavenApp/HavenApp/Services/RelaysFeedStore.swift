import SwiftUI
import Combine

/// This device's Relays feed choices, for the account that is open
/// (`RelaysFeedSelection`). UserDefaults `feed.relays.v1`, never synced and
/// never in the config that Copy Settings moves (plan §2c).
@MainActor
final class RelaysFeedStore: ObservableObject {
    static let shared = RelaysFeedStore()

    /// The open account's selection.
    @Published private(set) var selection = RelaysFeedSelection()
    /// The picker sheet is up. The top-bar chip, the empty state and the
    /// first visit all open it.
    @Published var showingPicker = false
    /// The picker opens by itself once per launch when nothing is picked.
    var offeredPicker = false

    private var all: RelaysFeedSelections
    private var account = ""
    private var cancellables = Set<AnyCancellable>()
    private let defaults: UserDefaults

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        all = RelaysFeedSelections.decode(defaults.data(forKey: RelaysFeedSelection.defaultsKey))
        reloadForAccount()
        ConfigService.shared.activeAccountSwitches
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reloadForAccount() }
            .store(in: &cancellables)
    }

    private func reloadForAccount() {
        account = ConfigService.shared.activeAccountHexPubkey
        selection = all.selection(for: account)
        showingPicker = false
    }

    /// The picker's Done: saves `next` for the open account.
    func save(_ next: RelaysFeedSelection) {
        if account != ConfigService.shared.activeAccountHexPubkey { reloadForAccount() }
        guard !account.isEmpty else { return }
        all.set(next, for: account)
        selection = next
        defaults.set(all.encoded(), forKey: RelaysFeedSelection.defaultsKey)
    }

    /// The account's own relays for the picker's "Your relays".
    var ownRelays: [(url: String, read: Bool, write: Bool)] {
        let config = ConfigService.shared.config
        return RelaysFeedSelection.ownRelays(read: config.readRelays, write: config.writeRelays)
    }

    /// Factory Reset: every account's, here and on disk.
    func forgetForReset() {
        all = RelaysFeedSelections()
        selection = RelaysFeedSelection()
        defaults.removeObject(forKey: RelaysFeedSelection.defaultsKey)
    }
}
