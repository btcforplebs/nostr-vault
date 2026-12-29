import Foundation

/// What one of the owner's own devices is to this one. The same four roles,
/// with the same labels, on iPhone, Android and Mac.
enum MeshDeviceRole: String, Codable, CaseIterable, Identifiable {
    case mac
    case phone
    case homeVault
    case browser

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mac: return "Desktop vault · full history"
        case .phone: return "Phone"
        case .homeVault: return "Mobile vault · new posts"
        case .browser: return "Browser vault"
        }
    }

    var icon: String {
        switch self {
        case .mac: return "desktopcomputer"
        case .phone: return "iphone"
        case .homeVault: return "house"
        case .browser: return "globe"
        }
    }

    /// What this device does for you, in one line.
    var job: String {
        switch self {
        case .mac: return "Keeps all your history. Syncs both ways."
        case .phone: return "Another phone of yours on the mesh."
        case .homeVault: return "Keeps your new posts and media, and sends your notes on."
        case .browser: return "Gets your new notes while this app is open."
        }
    }
}

/// One entry in My Devices: a mesh address, a name and a role.
struct MeshDevice: Codable, Hashable, Identifiable {
    var npub: String
    var name: String
    var role: MeshDeviceRole
    /// A Mac's or box's own web domain (`host`, no scheme), when it has one.
    /// Tells this device which https entry in the owner's lists is one of
    /// theirs, so it can tell which device is public on the web (multi-Mac
    /// rules §3.3). nil for phones and for entries saved before it.
    var domain: String? = nil

    /// Every saved field. A new saved field must be added here too (MeshDevicesTests checks `domain`).
    private enum CodingKeys: String, CodingKey { case npub, name, role, domain }

    var id: String { npub }

    /// The name, or the role when none was given.
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? role.label : trimmed
    }
}

/// One stored My Devices entry, or nil when this build can't read it (a role
/// from a newer build). Lets the list decode entry by entry.
struct LossyMeshDevice: Decodable {
    let device: MeshDevice?

    init(from decoder: Decoder) throws {
        device = try? MeshDevice(from: decoder)
    }
}

/// Where new photos go, in the words Mesh settings show on iPhone and Mac
/// and the website's home vault help page. There is no choice to make: the
/// "Photos go to" picker set a value nothing read (Logen 2026-11-05).
enum MeshPhotoPath {
    static let explainer = "New photos are saved on this device first. If you have a mobile vault, a copy goes to it over the mesh, and the mobile vault puts it on your public media server for you. If this device has its own media server, it uploads there itself."
}

/// Kept so an older config still decodes; nothing reads or shows it any more
/// (the picker is gone, `MeshPhotoPath`).
enum MeshPhotoDestination: String, CaseIterable, Identifiable {
    case publicServer = "public"
    case mac
    case both

    var id: String { rawValue }

    var label: String {
        switch self {
        case .publicServer: return "Media servers"
        case .mac: return "Desktop vault"
        case .both: return "Both"
        }
    }
}

/// The server that links two devices that can't reach each other directly.
enum MeshMiddleServer: String, CaseIterable, Identifiable {
    /// fips1 and fips2.iris.to: the route to anyone outside My Devices
    /// (follows' vaults read without a dial, a browser page, kiosk
    /// visitors). They see this phone's public IP while the mesh runs.
    case publicSeeds = "public"
    case none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .publicSeeds: return "Public (fips1, fips2.iris.to)"
        case .none: return "None"
        }
    }
}

enum MeshDevicesLogic {
    /// The finder relays every engine start used before they were editable.
    /// The engine's own defaults (damus, nos.lol, offchain.pub) carried no
    /// offers from Logen's network on 2026-10-21.
    static let defaultFinderRelays = [
        "wss://relay.nostr.net",
        "wss://nostr.bitcoiner.social",
        "wss://relay.btcforplebs.com",
    ]

    /// My Devices: the stored list, with the devices other settings point at
    /// (the Mac by its mesh address, the home vault, the browser page) kept in
    /// step. The home vault and the browser page each have one source of truth
    /// elsewhere, so a stored entry with that role whose source no longer names
    /// it is dropped. Macs are not: any number of Macs and boxes are your
    /// devices (multi-Mac rules §4), and the Mac setting names only the first,
    /// for older callers. A source with no stored entry yet gets one. Stored
    /// order is kept; new ones go last.
    static func merged(
        stored: [MeshDevice],
        macNpub: String?,
        homeVaultNpub: String?,
        browserNpub: String?
    ) -> [MeshDevice] {
        let sources: [(MeshDeviceRole, String?)] = [
            (.mac, macNpub), (.homeVault, homeVaultNpub), (.browser, browserNpub),
        ]
        func source(for role: MeshDeviceRole) -> String? {
            sources.first { $0.0 == role }?.1
        }
        var out: [MeshDevice] = []
        var seen = Set<String>()
        for device in stored where !seen.contains(device.npub) {
            if device.role != .phone, device.role != .mac, source(for: device.role) != device.npub { continue }
            seen.insert(device.npub)
            out.append(device)
        }
        for (role, npub) in sources {
            guard let npub, !seen.contains(npub) else { continue }
            seen.insert(npub)
            out.append(MeshDevice(npub: npub, name: "", role: role))
        }
        return out
    }

    /// The stored list with `device` in it: one entry per address, so adding
    /// an address again changes its name and role in place.
    static func adding(_ device: MeshDevice, to stored: [MeshDevice]) -> [MeshDevice] {
        var out = stored
        if let i = out.firstIndex(where: { $0.npub == device.npub }) {
            out[i] = device
        } else {
            // One home vault and one browser page: a new one replaces the old
            // entry, as it replaces the setting behind it. An old home vault
            // stays one of your devices, as a plain device: switching vaults
            // must not drop it from My Devices, its mesh access or the 10063
            // (2026-10-22: Mac to Moto dropped the Mac). Macs and phones add:
            // another Mac is another full copy (multi-Mac rules §4).
            if device.role == .homeVault {
                for i in out.indices where out[i].role == .homeVault { out[i].role = .phone }
            } else if device.role == .browser {
                out.removeAll { $0.role == .browser }
            }
            out.append(device)
        }
        return out
    }

    /// Every Mac and box in My Devices, the Mac setting's one first (older
    /// callers know only that one), then My Devices order, each once, never
    /// this device. A Mac set only in the setting counts too.
    static func macs(_ devices: [MeshDevice], macNpub: String?, ownNpub: String?) -> [String] {
        var out: [String] = []
        if let macNpub, macNpub != ownNpub { out.append(macNpub) }
        for device in devices where device.role == .mac && device.npub != ownNpub && !out.contains(device.npub) {
            out.append(device.npub)
        }
        return out
    }

    /// What the Mac setting names after `removed` leaves My Devices: the next
    /// Mac, so the Mac sync and older callers keep a Mac while one is left;
    /// nil when none is. Removing a Mac the setting doesn't name changes
    /// nothing (`.some(macNpub)`).
    static func macSettingAfterRemoving(_ removed: String, devices: [MeshDevice], macNpub: String?) -> String? {
        guard macNpub == removed else { return macNpub }
        return devices.first { $0.role == .mac && $0.npub != removed }?.npub
    }

    /// Every role whose setting names `npub`. One address can be two of them
    /// (the Mac that is also the home vault), and the list shows it once, so
    /// Remove has to clear them all.
    static func rolesNaming(
        _ npub: String,
        macNpub: String?,
        homeVaultNpub: String?,
        browserNpub: String?
    ) -> [MeshDeviceRole] {
        let sources: [(MeshDeviceRole, String?)] = [
            (.mac, macNpub), (.homeVault, homeVaultNpub), (.browser, browserNpub),
        ]
        return sources.filter { $0.1 == npub }.map(\.0)
    }

    static func removing(npub: String, from stored: [MeshDevice]) -> [MeshDevice] {
        stored.filter { $0.npub != npub }
    }

    /// How many of `devices` the running engine is connected to.
    static func inReachCount(_ devices: [MeshDevice], peers: Set<String>) -> Int {
        devices.filter { peers.contains($0.npub) }.count
    }

    /// The one status line under the Mesh switch.
    static func statusLine(enabled: Bool, running: Bool, inReach: Int, total: Int, blocked: Bool = false) -> String {
        guard enabled else { return "Off" }
        guard running else { return "On · starts when needed" }
        guard total > 0 else { return "On · no devices yet" }
        // As Android: the phone's own network, not the devices, is the problem.
        if blocked { return "On · your network blocks the mesh (UDP)" }
        return "On · \(inReach) of \(total) devices in reach"
    }

    /// The Mac's status line under the Mesh switch: the iPhone's words, with
    /// the Mac's own states. The Mac starts its engine at once (no "when
    /// needed") and never with an empty list.
    static func macStatusLine(enabled: Bool, running: Bool, starting: Bool, inReach: Int, total: Int) -> String {
        guard enabled else { return "Off" }
        guard total > 0 else { return "On · no devices yet" }
        guard running else { return starting ? "Starting…" : "On · not running" }
        return statusLine(enabled: true, running: true, inReach: inReach, total: total)
    }

    /// Start options for the Mac's engine: only My Devices reach it (the
    /// engine's `own_devices`), each dialed at start. Nil with no devices,
    /// because an empty `own_devices` would open the Mac to anyone; the Mac
    /// then stays off. `ownNpub` (this Mac) is left out. `meshDoorPort` is
    /// Haven's mesh door (HavenConfig.meshPlainPort), where strangers go.
    /// A follow's vault outside My Devices is read through the seeds without
    /// a dial (`read_anyone`), so it never learns this Mac's address.
    static func macEngineOptions(devices: [MeshDevice], ownNpub: String?, relays: [String], meshDoorPort: Int) -> [String: Any]? {
        let npubs = ownDevices(devices, ownNpub: ownNpub)
        guard !npubs.isEmpty else { return nil }
        // Strangers reach the Mac through the public seeds, capped
        // (fips-v2-android strangers.rs), and get only Haven's mesh door:
        // blob reads and owner-signed writes, never the relay port.
        guard (1...Int(UInt16.max)).contains(meshDoorPort) else { return nil }
        // `lan`: the Mac's answers carry its LAN address too, as the iPhone's
        // and the old helper's (`--lan`) do. A phone on the same Wi-Fi gets
        // only the shared public address without it, and most home routers
        // do not hairpin, so it never links. Only My Devices get answers.
        return [
            "own_devices": npubs,
            "relays": relays.isEmpty ? defaultFinderRelays : relays,
            "public_seeds": true,
            "strangers_port": meshDoorPort,
            "read_anyone": true,
            "lan": true,
        ]
    }

    /// The Mac's mesh UDP port: 47821, the one a Linux box or Start9 uses
    /// (fips-v2-android BOX_UDP_PORT), so the owner can open or forward one
    /// port. `override` is the `meshUdpPort` default (`defaults write
    /// <bundle id> meshUdpPort <port>`; 0 lets the OS pick); anything that is
    /// not a port keeps 47821. A taken port falls back to random in the engine.
    static let macUdpPort = 47821

    static func withMacUdpPort(_ options: [String: Any], override: Any?) -> [String: Any] {
        var options = options
        if let n = override as? Int, (0...Int(UInt16.max)).contains(n) {
            options["udp_port"] = n
        } else {
            options["udp_port"] = macUdpPort
        }
        return options
    }

    /// Start options for an iPhone sharing as a kiosk (home vault): the same
    /// own-devices engine as the Mac. Only My Devices get answers to their
    /// offers, so the home's addresses go to no one else, and are dialed at
    /// start; strangers reach the kiosk through the public seeds, capped,
    /// and get only Haven's mesh door, which serves blobs public notes name.
    /// `max_serve_bytes` is what strangers together may pull this sharing
    /// session (own devices are uncapped): a phone's data may be metered,
    /// and 1 MiB/s alone is 3.6 GB an hour (strangers.rs). The kiosk passes
    /// what is left of today's `KioskDailyBudget`.
    /// Nil with no other device listed: an empty `own_devices` would leave
    /// the kiosk open to anyone, so it does not start.
    /// `seeds` false (middle server None): no seeds, so no visitors reach
    /// the kiosk and follows' vaults are out of reach; own devices still are.
    static func kioskEngineOptions(devices: [MeshDevice], ownNpub: String?, relays: [String], meshDoorPort: Int, seeds: Bool = true, serveBytes: Int64 = kioskStrangersTotal) -> [String: Any]? {
        guard var options = macEngineOptions(devices: devices, ownNpub: ownNpub, relays: relays, meshDoorPort: meshDoorPort) else { return nil }
        options["max_serve_bytes"] = max(1, serveBytes)
        options["public_seeds"] = seeds
        return options
    }

    /// Strangers' total per day, all kiosk sharing sessions together.
    static let kioskStrangersTotal: Int64 = 1 << 30

    /// Start options for an iPhone that reads: the Mac and the vaults of
    /// people you follow. Offers are answered for My Devices only (for no
    /// one with none listed), and a vault outside My Devices is read through
    /// the public seeds without a dial (`read_anyone`), so it never learns
    /// this phone's address. `seeds` is false when the middle server is set
    /// to None: those vaults are then out of reach and photos load from
    /// their URL, but the engine is still never open.
    static func clientEngineOptions(devices: [MeshDevice], ownNpub: String?, relays: [String], seeds: Bool) -> [String: Any] {
        return [
            "own_devices": ownDevices(devices, ownNpub: ownNpub),
            "read_anyone": true,
            "relays": relays.isEmpty ? defaultFinderRelays : relays,
            "public_seeds": seeds,
            // LAN candidates go only to My Devices: they alone get answers or dials.
            "lan": true,
        ]
    }

    /// A Mac with no other device listed, while it shows a `.fips` page: it
    /// reads through the public seeds and nothing else. No ad, no answer to
    /// anyone's offer (`read_anyone` with no `own_devices`), no strangers'
    /// port, no LAN address, a random UDP port. Nil with a device listed:
    /// the Mac's own engine (`macEngineOptions`) runs then.
    static func macPageEngineOptions(devices: [MeshDevice], ownNpub: String?) -> [String: Any]? {
        guard ownDevices(devices, ownNpub: ownNpub).isEmpty else { return nil }
        return ["read_anyone": true, "relays": defaultFinderRelays, "public_seeds": true, "no_advert": true]
    }

    /// The engine's `own_devices`: My Devices without this device, each once.
    static func ownDevices(_ devices: [MeshDevice], ownNpub: String?) -> [String] {
        var npubs: [String] = []
        for device in devices where device.npub != ownNpub && !npubs.contains(device.npub) {
            npubs.append(device.npub)
        }
        return npubs
    }

    enum EngineAfterDevicesChange: Equatable {
        case keep
        /// Kiosk mode starts again with the new list: a removed device's
        /// open session drops, and its next offer gets no answer.
        case restartKiosk
        /// The client engine stops; the next dial starts it with the new list.
        case stopClient
    }

    /// What a running engine does after My Devices changes (NIP-F1: a lost
    /// phone's mesh npub must stop reaching the owner's other vaults). The
    /// engine's `own_devices` is fixed at start, so a changed list means a
    /// restart, as on the Mac (MacFipsMeshService.sync) and Android.
    static func engineAfterDevicesChange(before: [MeshDevice], after: [MeshDevice], ownNpub: String?,
                                         kiosk: Bool, client: Bool) -> EngineAfterDevicesChange {
        guard ownDevices(before, ownNpub: ownNpub) != ownDevices(after, ownNpub: ownNpub) else { return .keep }
        if kiosk { return .restartKiosk }
        if client { return .stopClient }
        return .keep
    }

    /// A finder relay as typed: `wss://` added when missing, trailing
    /// slashes dropped. Nil for anything that is not a websocket host.
    static func normalizedFinderRelay(_ input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.lowercased().hasPrefix("wss://") && !text.lowercased().hasPrefix("ws://") {
            guard !text.contains("://") else { return nil }
            text = "wss://" + text
        }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let host = url.host, !host.isEmpty, !host.contains(" ") else { return nil }
        return text
    }
}

/// The public FIPS nodes FIPS Node links to beside its own peers
/// (fips-apple app-common/PublicBootstrap.swift): join.fips.network's
/// recommended nodes, two picked from an FNV-1a hash of this device's mesh
/// npub, one that offers TCP and one other. Same list, same picks, so an
/// `npub….fips` site that is on the public FIPS backbone, and not one of
/// your vault peers, is reachable from NV's own mesh too.
///
/// Mesh key only, never the account key. No addresses are shipped: the
/// engine reads each node's signed advert (kind 37195) at dial time. Those
/// adverts are on relay.damus.io and offchain.pub, not on the default
/// finder relays (checked 2026-12-15: damus 5 of 7, finders 0 of 7), so
/// both go into the engine's relay list beside the owner's finders.
enum MeshPublicBootstrap {
    struct Node: Equatable {
        let name: String
        let npub: String
        /// Its advert offered TCP beside UDP when the list was made. Only
        /// used to choose, as FIPS Node and Android do.
        let tcp: Bool
    }

    static let pickCount = 2

    /// Where the recommended nodes' adverts are.
    static let advertRelays = ["wss://relay.damus.io", "wss://offchain.pub"]

    /// join.fips.network's recommended nodes, as FIPS Node lists them (2026-12-09).
    static let recommended: [Node] = [
        .init(name: "test-us01", npub: "npub1qmc3cvfz0yu2hx96nq3gp55zdan2qclealn7xshgr448d3nh6lks7zel98", tcp: false),
        .init(name: "test-us02", npub: "npub10yffd020a4ag8zcy75f9pruq3rnghvvhd5hphl9s62zgp35s560qrksp9u", tcp: true),
        .init(name: "test-us03", npub: "npub136yqae6na688fs75g95ppps3lxe07fvxefj77938zf47uhm6074sxw8ctm", tcp: true),
        .init(name: "test-us04", npub: "npub1gd7ye2qp2lphhzx75fynnjzaxx4dqanddecet0wtt5ss5ek8h9ps62wdkf", tcp: false),
        .init(name: "test-de01", npub: "npub1260n42s06vzc7796w0fh3ny7zcpw6tlk4gq3940gmfrzl5c9pv2s3657q8", tcp: false),
        .init(name: "test-es01", npub: "npub17lpmzulpc98d8ff727k6e98atxn3phzupzsqqwe54ytduym747ws4tw5zm", tcp: false),
        .init(name: "test-uk01", npub: "npub1u0z26dc4qeneu5rvwvmpfhtwh3522ed6rlgxr9jarrfnjrc6ew4qxjysrs", tcp: false),
    ]

    /// The two nodes for the device whose mesh npub is `ownNpub`: one that
    /// offers TCP, then one of the others. Bit for bit FIPS Node's `pick`.
    static func pick(ownNpub: String) -> [Node] {
        let seed = fnv1a(Array(ownNpub.utf8))
        let withTCP = recommended.filter(\.tcp)
        var chosen: [Node] = []
        if !withTCP.isEmpty {
            chosen.append(withTCP[Int(seed % UInt64(withTCP.count))])
        }
        let rest = recommended.filter { r in !chosen.contains { $0.npub == r.npub } }
        var i = UInt64(seed >> 32)
        while chosen.count < pickCount, !rest.isEmpty {
            let next = rest[Int(i % UInt64(rest.count))]
            if !chosen.contains(where: { $0.npub == next.npub }) { chosen.append(next) }
            i &+= 1
        }
        return chosen
    }

    /// FNV-1a 64, as FIPS Node and Android.
    static func fnv1a(_ bytes: [UInt8]) -> UInt64 {
        bytes.reduce(0xcbf2_9ce4_8422_2325) { h, b in (h ^ UInt64(b)) &* 0x0100_0000_01b3 }
    }

    /// `options` with this device's two picks dialed at start (the engine's
    /// `peers`) and their advert relays added, when the options join the
    /// public seeds. The middle server set to None (`public_seeds` false or
    /// missing) means no public servers at all, so nothing changes then,
    /// and nothing changes without a mesh npub. The picks are public relays
    /// of the mesh, never own devices: they get no answers beyond what any
    /// configured peer gets, and never reach the owner's stack.
    static func applied(to options: [String: Any], ownNpub: String?) -> [String: Any] {
        guard options["public_seeds"] as? Bool == true, let ownNpub, !ownNpub.isEmpty else { return options }
        var out = options
        var peers = options["peers"] as? [String] ?? []
        for node in pick(ownNpub: ownNpub) where !peers.contains(node.npub) { peers.append(node.npub) }
        out["peers"] = peers
        var relays = options["relays"] as? [String] ?? []
        if relays.isEmpty { relays = MeshDevicesLogic.defaultFinderRelays }
        for relay in advertRelays where !relays.contains(relay) { relays.append(relay) }
        out["relays"] = relays
        return out
    }
}

extension HavenConfig {
    /// Where a posted photo goes; an unknown stored value reads as the default.
    var photoDestination: MeshPhotoDestination {
        get { MeshPhotoDestination(rawValue: meshPhotoDestination) ?? .publicServer }
        set { meshPhotoDestination = newValue.rawValue }
    }
}
