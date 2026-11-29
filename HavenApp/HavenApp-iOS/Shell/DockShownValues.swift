import Combine
import SwiftUI

// MARK: - Values the dock shows

// The dock watched whole services (NostrService, FeedService, DMService) and
// rebuilt on every profile batch and live note: 9 bar bodies per Profile
// tap, ~1.6 per live note. These publish only the few values the dock draws,
// and only when they change (dock perf review 2026-11-29 #1).

/// The active account's picture: the dock's Profile tab and folded avatar.
@MainActor
final class DockActiveAvatar: ObservableObject {
    static let shared = DockActiveAvatar()
    @Published private(set) var url: URL?

    private var cancellable: AnyCancellable?

    private init() {
        // `$profiles` sends in willSet with the new value, so map the value
        // it carries rather than reading the service.
        cancellable = NostrService.shared.$profiles
            .combineLatest(ConfigService.shared.$activeAccountHexPubkey)
            .map { profiles, hex in profiles[hex]?.pictureURL }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] url in self?.url = url }
        url = NostrService.shared.profiles[ConfigService.shared.activeAccountHexPubkey]?.pictureURL
    }
}

/// The names of the accounts on this device, for the profile picture's
/// VoiceOver actions ("Switch to ..."). The menu's rows themselves are built
/// from the service when a hold lands.
@MainActor
final class DockAccountNames: ObservableObject {
    static let shared = DockAccountNames()
    @Published private(set) var names: [String?] = []

    private var cancellable: AnyCancellable?

    private init() {
        cancellable = NostrService.shared.$profiles
            .combineLatest(ConfigService.shared.$activeAccountHexPubkey)
            .map { profiles, _ in Self.names(profiles) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] names in self?.names = names }
    }

    private static func names(_ profiles: [String: FeedProfile]) -> [String?] {
        ConfigService.shared.allAccountNpubs.map { npub in
            Bech32.decode(npub).flatMap { profiles[$0.hexString]?.bestName }
        }
    }
}

/// The feed being read: the Feed tab's VoiceOver value.
@MainActor
final class DockFeedMode: ObservableObject {
    static let shared = DockFeedMode()
    @Published private(set) var mode: FeedMode

    private var cancellable: AnyCancellable?

    private init() {
        mode = FeedService.shared.feedMode
        cancellable = FeedService.shared.$feedMode
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mode in self?.mode = mode }
    }
}
