#if os(iOS)
import Foundation

/// The running engine's view of My Devices: direct links, seed routes and a
/// blocked network (MeshReach).
extension FipsMeshService {
    /// This phone's network blocks the mesh: up a while with public seeds on,
    /// and nothing linked.
    var meshBlocked: Bool {
        guard let s = status else { return false }
        return MeshReach.blocked(running: s.running, publicSeeds: FipsMeshSettings.middleServer == .publicSeeds,
                                 uptime: s.uptime_s ?? 0, peers: s.peers ?? [])
    }

    /// How `npub` is reached; nil while the engine is not running.
    func reach(_ npub: String) -> MeshReach? {
        guard let s = status, s.running else { return nil }
        return MeshReach.of(npub, peers: s.peers ?? [], sessions: s.sessions ?? [], blocked: meshBlocked)
    }

    /// Npubs on the mesh now, directly or through a seed.
    var reachedNpubs: Set<String> {
        Set((status?.peers ?? []) + (status?.sessions ?? []))
    }
}
#endif
