import Combine
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Reads the river's real data from what the app already holds, and again
/// whenever that changes while the river is on screen. It only reads: no
/// setting is written and no relay is asked.
@MainActor
final class RelayRiverModel: ObservableObject {
    @Published private(set) var map = RiverMap()
    /// The first read is in.
    @Published private(set) var loaded = false
    let traffic = RiverTraffic()

    private var watch: AnyCancellable?
    private var work: Task<Void, Never>?

    /// Many of these change in bursts (a feed load touches dozens of relays).
    private static let settle: RunLoop.SchedulerTimeType.Stride = .milliseconds(400)

    func start() {
        guard watch == nil else { return }
        read()
        let changes: [AnyPublisher<Void, Never>] = [
            ConfigService.shared.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            NostrService.shared.$outboxRelays.map { _ in }.eraseToAnyPublisher(),
            NostrService.shared.$relayLists.map { _ in }.eraseToAnyPublisher(),
            FeedService.shared.$followedPubkeys.map { _ in }.eraseToAnyPublisher(),
            RelayStatusRecorder.shared.$statuses.map { _ in }.eraseToAnyPublisher(),
            GroupService.shared.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            // "Will change": the rows are in place one turn later.
            MessagesRelays.shared.$rows.map { _ in }.receive(on: DispatchQueue.main).eraseToAnyPublisher(),
            MeshCopyV2Service.shared.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            Self.meshChanges,
        ]
        watch = Publishers.MergeMany(changes)
            .throttle(for: Self.settle, scheduler: RunLoop.main, latest: true)
            .sink { [weak self] in self?.read() }
    }

    func stop() {
        watch = nil
        work?.cancel()
        traffic.stop()
    }

    private static var meshChanges: AnyPublisher<Void, Never> {
        #if os(iOS)
        FipsMeshService.shared.objectWillChange.map { _ in }.eraseToAnyPublisher()
        #else
        MacFipsMeshService.shared.objectWillChange.map { _ in }.eraseToAnyPublisher()
        #endif
    }

    private func read() {
        traffic.listen(to: FeedService.shared.feedClients)
        let config = ConfigService.shared.config, account = config.activeRelayAccount
        let nostr = NostrService.shared
        let hex = ConfigService.shared.activeAccountHexPubkey
        var lists = RiverMap.Lists()
        lists.read = config.accountFeedRelays
        lists.write = config.accountBlastrRelays
        lists.messages = config.dmInboxRelays(for: account)
        lists.planned = Array(FeedService.shared.outboxPlan.keys)
        lists.blocked = config.blockedRelays
        lists.own = config.desktopVaultWssURLs + config.ownPublicRelays + config.ownHavenDMInboxURLs
        let follows = FeedService.shared.followedPubkeys, posts = nostr.outboxRelays, reads = nostr.relayLists
        let groupRelays = Self.groupRelays(), devices = Self.devices(config)
        work?.cancel()
        // Thousands of follows' lists: counted off the main thread.
        work = Task { [weak self] in
            let ends = await Task.detached(priority: .userInitiated) {
                RiverMap.ends(lists, follows: follows, posts: posts, reads: reads)
            }.value
            guard let self, !Task.isCancelled, ConfigService.shared.activeAccountHexPubkey == hex else { return }
            let map = RiverMap(sources: ends.sources, outlets: ends.outlets, groupRelays: groupRelays, devices: devices,
                               relaysKnown: ends.known)
            if map != self.map { self.map = map }
            if !self.loaded { self.loaded = true }
        }
    }

    /// The relays on top of Messages, in the same order and by the same names.
    private static func groupRelays() -> [RiverMap.GroupRelay] {
        let states = GroupService.shared.states
        return MessagesRelays.shared.rows.map {
            RiverMap.GroupRelay($0, members: { states[$0]?.members?.map(\.pubkey) }, shown: { CleanMode.shown($0) })
        }
    }

    /// This device, then the account's others as Vault Mesh lists them.
    private static func devices(_ config: HavenConfig) -> [RiverMap.Device] {
        #if os(iOS)
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        let this = RiverMap.Device(id: "this", name: pad ? "This iPad" : "This iPhone", icon: pad ? "ipad" : "iphone",
                                   status: "You're here", inReach: true)
        let entries = DevicesPageLogic.entries(devices: FipsMeshDevices.current(config), vaults: config.desktopVaultsInEffect)
        #else
        let this = RiverMap.Device(id: "this", name: "This Mac", icon: "desktopcomputer", status: "You're here", inReach: true)
        let own = MacFipsMeshService.shared.ownNpub
        let entries = DevicesPageLogic.entries(devices: config.meshDevices.filter { $0.npub != own }, vaults: config.archyVaults)
        #endif
        return [this] + entries.map { entry in
            let connected = DeviceLive.connected(entry.meshNpub)
            let status = DeviceLive.status(entry.peer, connected: connected, adverts: [], checked: false)
            // Only a link that is up: a copy being tried also says "Copying…".
            return RiverMap.Device(id: entry.id, name: entry.name, icon: entry.kind.icon, status: status.text, inReach: connected == true)
        }
    }
}
