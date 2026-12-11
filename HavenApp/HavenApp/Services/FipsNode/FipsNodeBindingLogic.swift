import Foundation

/// FIPS Node binding (NV FIPS Node P2; haven-go mesh_node_binding.go has the
/// checks). This device signs, with its mesh key and never the account key,
/// one kind-30078 event naming the npub of the FIPS Node it runs on, and puts
/// it on the finder relays. Its paired devices fetch it, check it, and let the
/// node's key in as this device (mixed pair: one side on FIPS Node, one still
/// on NV's engine). The pure part, unit-tested.
enum FipsNodeBindingLogic {
    static let kind = 30078
    static let d = "nostrvault/fips-node-binding"

    /// One checked binding: the node npub it names, the event's JSON and its
    /// created_at (the newest wins).
    struct Record: Codable, Equatable {
        var node: String
        var event: String
        var at: Int64
    }

    /// The tags of this device's binding to `node`.
    static func tags(node: String) -> [[String]] {
        [["d", d], ["node", node]]
    }

    /// The relay filter for the bindings of the devices whose mesh keys are
    /// `authors` (hex).
    static func filter(authors: [String]) -> [String: Any] {
        ["kinds": [kind], "authors": authors, "#d": [d]]
    }

    /// Whether this device must sign a new binding: none yet, or FIPS Node's
    /// npub changed (reset or reinstall). The same node keeps the old one,
    /// which is only sent again.
    static func needsNewBinding(own: Record?, node: String) -> Bool {
        own?.node != node
    }

    /// `records` with `fetched` (mesh npub -> checked record) merged in, the
    /// newest per device winning, and limited to `devices` (an unpaired
    /// device's binding goes with it).
    static func merged(_ records: [String: Record], fetched: [String: Record], devices: Set<String>) -> [String: Record] {
        var out: [String: Record] = [:]
        for npub in devices {
            let kept = records[npub]
            let got = fetched[npub]
            switch (kept, got) {
            case let (k?, g?): out[npub] = g.at > k.at ? g : k
            case let (k?, nil): out[npub] = k
            case let (nil, g?): out[npub] = g
            default: break
            }
        }
        return out
    }

    /// `devices` with each one's checked binding attached (MeshDevice.node),
    /// so the engine's own_devices and the relay's paired set carry it. A
    /// node npub claimed by two devices, or that is itself a listed device,
    /// is attached to none (haven-go drops it too).
    static func attach(_ devices: [MeshDevice], records: [String: Record]) -> [MeshDevice] {
        var claims: [String: Int] = [:]
        let listed = Set(devices.map(\.npub))
        for npub in listed { if let node = records[npub]?.node { claims[node, default: 0] += 1 } }
        return devices.map { device in
            var device = device
            if let record = records[device.npub], claims[record.node] == 1, !listed.contains(record.node) {
                device.node = record.node
                device.binding = record.event
            } else {
                device.node = nil
                device.binding = nil
            }
            return device
        }
    }
}
