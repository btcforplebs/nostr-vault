import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// FIPS Node bindings on this device (FipsNodeBindingLogic): signs and sends
/// this device's own when FIPS Node is seen running, and fetches the paired
/// devices' from the finder relays. A changed set goes to the relay's paired
/// set and the mesh engine's own_devices (the engine restarts with it, as for
/// any My Devices change). The trust-sheet offer is not here (it waits on
/// FIPS Node's `fipsnode://trust`, P0a).
@MainActor
final class FipsNodeBindings {
    static let shared = FipsNodeBindings()

    private static let recordsKey = "fipsNodeBindings.v1"
    private static let ownKey = "fipsNodeOwnBinding.v1"
    /// Fetch at most this often (launch and foreground ask).
    private static let refreshEvery: TimeInterval = 10 * 60

    private var observers: Set<AnyCancellable> = []
    private var lastRefresh: Date?
    private var refreshing = false
    /// The node whose binding was sent this launch: sent again once per launch.
    private var sentFor: String?

    // MARK: Store

    /// The paired devices' checked bindings, by mesh npub.
    nonisolated static var records: [String: FipsNodeBindingLogic.Record] {
        guard let data = UserDefaults.standard.data(forKey: recordsKey),
              let records = try? JSONDecoder().decode([String: FipsNodeBindingLogic.Record].self, from: data) else { return [:] }
        return records
    }

    private static func save(_ records: [String: FipsNodeBindingLogic.Record]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(records), forKey: recordsKey)
    }

    /// This device's own binding, as last signed.
    private static var own: FipsNodeBindingLogic.Record? {
        get {
            UserDefaults.standard.data(forKey: ownKey).flatMap { try? JSONDecoder().decode(FipsNodeBindingLogic.Record.self, from: $0) }
        }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: ownKey) }
    }

    /// `devices` with their checked bindings attached.
    nonisolated static func attach(_ devices: [MeshDevice]) -> [MeshDevice] {
        FipsNodeBindingLogic.attach(devices, records: records)
    }

    /// The node npub a binding names for `meshNpub`, checked by the engine's
    /// own rules (NodeBindingNodeC); nil when it is not a good binding.
    nonisolated static func checkedNode(eventJSON: String, meshNpub: String) -> String? {
        let result = eventJSON.withCString { e in
            meshNpub.withCString { m in NodeBindingNodeC(UnsafeMutablePointer(mutating: e), UnsafeMutablePointer(mutating: m)) }
        }
        guard let result else { return nil }
        defer { free(result) }
        let node = String(cString: result)
        return node.isEmpty ? nil : node
    }

    // MARK: Start

    /// Call once at launch, after FipsNodeProbe.shared.start().
    func start() {
        guard observers.isEmpty else { return }
        FipsNodeProbe.shared.$state
            .removeDuplicates()
            .sink { [weak self] state in
                if case let .running(npub?, _) = state { self?.publishOwn(node: npub) }
            }
            .store(in: &observers)
        #if canImport(UIKit)
        let foreground = UIApplication.willEnterForegroundNotification
        #else
        let foreground = NSApplication.didBecomeActiveNotification
        #endif
        NotificationCenter.default.publisher(for: foreground)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &observers)
        refresh()
    }

    // MARK: Own binding

    /// Signs this device's binding to `node` with the mesh key (never the
    /// account key) when there is none or FIPS Node's npub changed, and
    /// sends it to the finder relays.
    func publishOwn(node: String) {
        guard let meshNpub = MeshKeySigner.npub(), node != meshNpub else { return }
        var record = Self.own
        if record == nil || FipsNodeBindingLogic.needsNewBinding(own: record, node: node) {
            guard let event = MeshKeySigner.sign(kind: FipsNodeBindingLogic.kind, content: "",
                                                 tags: FipsNodeBindingLogic.tags(node: node)),
                  let data = try? JSONEncoder().encode(event), let json = String(data: data, encoding: .utf8),
                  Self.checkedNode(eventJSON: json, meshNpub: meshNpub) == node else { return }
            record = FipsNodeBindingLogic.Record(node: node, event: json, at: event.created_at)
            Self.own = record
            sentFor = nil
        }
        guard let record, sentFor != node,
              let dict = (try? JSONSerialization.jsonObject(with: Data(record.event.utf8))) as? [String: Any] else { return }
        sentFor = node
        NostrService.shared.broadcastRawEvent(dict, to: MeshPairingHello.finderRelays)
    }

    // MARK: Paired devices' bindings

    /// This device's paired list, as the engine gets it.
    private static func currentDevices() -> [MeshDevice] {
        #if os(iOS)
        FipsMeshDevices.current(ConfigService.shared.config)
        #else
        attach(ConfigService.shared.config.meshDevices)
        #endif
    }

    /// Fetches the paired devices' bindings (at most every 10 min unless
    /// `force`), keeps the newest checked one each, and on a change hands
    /// the new set to the relay and the engine.
    func refresh(force: Bool = false) {
        guard !refreshing else { return }
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < Self.refreshEvery { return }
        let devices = Self.currentDevices()
        let authors = devices.compactMap { device -> String? in
            guard let decoded = Bech32.decode(device.npub), decoded.hrp == "npub" else { return nil }
            return decoded.hexString
        }
        guard !authors.isEmpty else { return }
        refreshing = true
        lastRefresh = Date()
        let relays = MeshPairingHello.finderRelays
        Task { @MainActor in
            defer { refreshing = false }
            let events = await NostrService.shared.fetchEvents(filter: FipsNodeBindingLogic.filter(authors: authors), from: relays)
            var fetched: [String: FipsNodeBindingLogic.Record] = [:]
            for event in events {
                guard let data = Bech32.hexToData(event.pubkey),
                      let meshNpub = Bech32.encode(hrp: "npub", data: data),
                      let json = (try? JSONEncoder().encode(event)).flatMap({ String(data: $0, encoding: .utf8) }),
                      let node = Self.checkedNode(eventJSON: json, meshNpub: meshNpub) else { continue }
                if let had = fetched[meshNpub], had.at >= event.created_at { continue }
                fetched[meshNpub] = .init(node: node, event: json, at: event.created_at)
            }
            apply(fetched: fetched)
        }
    }

    private func apply(fetched: [String: FipsNodeBindingLogic.Record]) {
        let old = Self.records
        let before = Self.currentDevices()
        let next = FipsNodeBindingLogic.merged(old, fetched: fetched, devices: Set(before.map(\.npub)))
        guard next != old else { return }
        Self.save(next)
        #if os(iOS)
        // The relay's paired set and, when the list changed, the engine.
        FipsMeshService.shared.myDevicesChanged(from: before)
        #else
        MacFipsMeshService.shared.sync()
        #endif
    }
}
