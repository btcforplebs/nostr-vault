import Foundation
import Network

/// Nearby over a hotspot or shared Wi-Fi, for devices with no AWDL (an
/// Android phone's hotspot, Tara's Wi-Fi Direct/NSD twin). Same advert
/// (`_fips._udp`, TXT npub + v), same smaller-npub-dials rule. The engine's
/// own socket reaches these networks, so there is no relay on the way out:
/// the dialing side resolves the advert and hands the engine the peer's
/// private IPv4 address (NvFipsConnectLocal). The way in is the listener,
/// relayed like AWDL. A device seen over AWDL always uses AWDL, so iPhone to
/// iPhone stays AWDL only.
enum NearbyLAN {
    /// A hotspot or Wi-Fi interface: `en*` (Wi-Fi, Ethernet) or `bridge*`
    /// (a Mac or iPhone sharing its connection).
    static func isLAN(interfaceName: String) -> Bool {
        interfaceName.hasPrefix("en") || interfaceName.hasPrefix("bridge")
    }

    /// Every interface the path can use is a LAN one.
    static func pathIsLANOnly(interfaceNames: [String]) -> Bool {
        !interfaceNames.isEmpty && interfaceNames.allSatisfy(isLAN)
    }

    /// The addresses NvFipsConnectLocal takes: private or link-local IPv4
    /// (10/8, 172.16/12, 192.168/16, 169.254/16). Same rule as the Rust side.
    static func isNearbyV4(_ o: [UInt8]) -> Bool {
        guard o.count == 4 else { return false }
        return o[0] == 10 || (o[0] == 172 && (16...31).contains(o[1]))
            || (o[0] == 192 && o[1] == 168) || (o[0] == 169 && o[1] == 254)
    }

    /// Whether an inbound flow's sender may be a hotspot/LAN neighbour: a
    /// nearby IPv4 address, or IPv6 link-local, on a LAN interface (or one not
    /// named yet; the path is checked again on ready).
    static func inboundMayBeLAN(v4: [UInt8]?, isLinkLocalV6: Bool, interfaceName: String?) -> Bool {
        if let name = interfaceName, !isLAN(interfaceName: name) { return false }
        if let v4 { return isNearbyV4(v4) }
        return isLinkLocalV6
    }

    /// `a.b.c.d:port` from a resolved endpoint, only for a nearby IPv4.
    static func address(_ endpoint: NWEndpoint?) -> String? {
        guard case let .hostPort(host, port)? = endpoint, case let .ipv4(a) = host,
              isNearbyV4([UInt8](a.rawValue)), port.rawValue != 0 else { return nil }
        return "\([UInt8](a.rawValue).map(String.init).joined(separator: ".")):\(port.rawValue)"
    }
}
