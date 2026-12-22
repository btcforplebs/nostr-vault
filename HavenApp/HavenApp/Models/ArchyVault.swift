import Foundation

/// How a vault that runs as an app on an Archy box (Archipelago OS) is
/// reached: the box's own FIPS node, the port the box opens for the vault,
/// and the vault's own ID (PLANS/NV_ARCHY_CONTRACT_2026_12_22 §2). It is
/// never reached by NV's own engine, a `.fips` name, a web address or the
/// home network, so a `DesktopVault` that has one has no `meshNpub` and no
/// `httpsURL`.
struct ArchyVaultLink: Codable, Hashable {
    /// The box's FIPS node: the one to dial. It changes when the box's node
    /// is reset, and nothing is signed for it.
    let nodeNpub: String
    /// The vault's port on that node. 80 there is the box's own dashboard.
    let port: UInt16
    /// The vault's name in everything this device signs for it. Not a node:
    /// never dialled.
    let vaultID: String
    /// The account the vault keeps.
    let ownerNpub: String

    init?(nodeNpub: String, port: Int, vaultID: String, ownerNpub: String) {
        guard let node = Self.npub(nodeNpub), let vault = Self.npub(vaultID), let owner = Self.npub(ownerNpub),
              Set([node, vault, owner]).count == 3,
              port != FipsNodeRouteLogic.meshPort, let port = UInt16(exactly: port), port > 0 else { return nil }
        self.nodeNpub = node
        self.port = port
        self.vaultID = vault
        self.ownerNpub = owner
    }

    private static func npub(_ text: String) -> String? {
        FipsNodeRouteLogic.fipsAddress(npub: text) == nil ? nil : text.lowercased()
    }

    private enum CodingKeys: String, CodingKey { case nodeNpub, port, vaultID, ownerNpub }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let link = ArchyVaultLink(nodeNpub: try c.decode(String.self, forKey: .nodeNpub),
                                        port: try c.decode(Int.self, forKey: .port),
                                        vaultID: try c.decode(String.self, forKey: .vaultID),
                                        ownerNpub: try c.decode(String.self, forKey: .ownerNpub)) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not an Archy vault link"))
        }
        self = link
    }

    /// What the copy record, the send lanes and the engine's token file call
    /// this vault (ArchyPeer).
    var peer: String { ArchyPeer.prefix + vaultID }
}

/// An Archy vault where the app names an own device by its mesh npub (copy,
/// send lanes, deletes): `archy:<vault ID>`. Not an npub on purpose: NV's
/// engine can't dial it, and one left over from a removed vault goes nowhere.
enum ArchyPeer {
    static let prefix = "archy:"

    static func vaultID(_ peer: String) -> String? {
        peer.hasPrefix(prefix) ? String(peer.dropFirst(prefix.count)) : nil
    }

    /// The `p` a request for `peer` is signed for: the vault ID, or the mesh
    /// npub of any other device.
    static func receiver(_ peer: String) -> String { vaultID(peer) ?? peer }
}

extension HavenConfig {
    /// The vaults on Archy boxes, on the iPhone and the Mac alike.
    var archyVaults: [DesktopVault] { desktopVaults.filter { $0.archy != nil } }

    func archyLink(vaultID: String) -> ArchyVaultLink? {
        archyVaults.lazy.compactMap(\.archy).first { $0.vaultID == vaultID }
    }

    /// The Archy vaults that keep `ownerNpub`'s things: the only ones its
    /// files are sent to and its deletes reach.
    func archyVaults(ownerNpub: String) -> [DesktopVault] {
        archyVaults.filter { $0.archy?.ownerNpub == ownerNpub.lowercased() }
    }

    func archyPeers(ownerNpub: String) -> [String] {
        archyVaults(ownerNpub: ownerNpub).compactMap(\.archy?.peer)
    }

    /// Adds the vault, or gives one already here its new way there (the box's
    /// node was reset, or this device was removed and added again).
    mutating func setArchyVault(_ link: ArchyVaultLink, name: String) {
        if let i = desktopVaults.firstIndex(where: { $0.archy?.vaultID == link.vaultID }) {
            desktopVaults[i].archy = link
            return
        }
        addDesktopVault(DesktopVault(id: link.peer, name: name, kind: .box, archy: link, order: 0))
    }
}
