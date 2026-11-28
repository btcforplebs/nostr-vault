import Foundation

/// How a device of yours is reached, beyond in reach / Offline (Android
/// MeshReach.kt). A device the engine has no direct link to can still be
/// reached through a public seed both link to, when the direct UDP punch
/// fails (a firewall): the engine lists it under `sessions`, not `peers`.
/// And when this phone has not linked even a seed, with seeds on, its own
/// network blocks the mesh's UDP. Pure, for MediaLogicTests.
enum MeshReach: Equatable {
    /// A direct link.
    case direct
    /// No direct link, but a session through a public seed.
    case seed
    /// This phone's network blocks the mesh.
    case blocked
    /// None of those.
    case none

    static let viaSeedLine = "On the mesh through a public seed · slower"
    static let blockedLine = "Your network blocks the mesh (UDP)"
    /// Seeds usually link within a few seconds; give a slow network this
    /// long before blaming it.
    static let blockedAfter: UInt64 = 30

    /// Up a while with public seeds on, and nothing linked, not even a seed.
    static func blocked(running: Bool, publicSeeds: Bool, uptime: UInt64, peers: [String]) -> Bool {
        running && publicSeeds && uptime >= blockedAfter && peers.isEmpty
    }

    static func of(_ npub: String, peers: [String], sessions: [String], blocked: Bool) -> MeshReach {
        if peers.contains(npub) { return .direct }
        if sessions.contains(npub) { return .seed }
        return blocked ? .blocked : .none
    }

    /// On the mesh: directly or through a seed.
    var reached: Bool { self == .direct || self == .seed }

    /// The row's line when it says more than the advert can: nil leaves the
    /// row to `MyDevicesStatus.settingsRow`.
    var rowLine: (text: String, on: Bool)? {
        switch self {
        case .seed: return (Self.viaSeedLine, true)
        case .blocked: return (Self.blockedLine, false)
        case .direct, .none: return nil
        }
    }
}
