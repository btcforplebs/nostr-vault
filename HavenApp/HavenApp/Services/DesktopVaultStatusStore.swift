#if os(iOS)
import Foundation

/// "Your desktop Vault": this phone's desktop Vault's status, read over the
/// mesh (`VaultStatusFromC`, docs/MESH_COPY_V2_CONTRACT.md §6.7) with the
/// copy token, only while the card is on screen. The last good answer and
/// when it came are kept, so the card can say how old it is when the
/// desktop is out of reach. Android twin: `DesktopVaultStatusStore.kt`.
@MainActor
final class DesktopVaultStatusStore: ObservableObject {
    static let shared = DesktopVaultStatusStore()

    struct Kept: Codable, Equatable {
        var peer: String
        var fetchedAt: Int64
        var json: Data
    }

    /// One computer's last good answer, when it came, and the last try's
    /// error (out of reach, not paired yet, an older desktop).
    struct Reading {
        var status: VaultStatus?
        var fetchedAt: Int64 = 0
        var lastError: String?
        var checking = false
    }

    /// Keyed by the computer's mesh address: the dashboard card and a
    /// computer's page can be on screen at once, each reading its own
    /// computer (Tron should-fix 1 on #3546).
    @Published private(set) var readings: [String: Reading] = [:]

    private static let key = "desktopVaultStatus.kept"
    private static let keyByPeer = "desktopVaultStatus.keptByPeer"
    /// Goes up at a factory reset: an answer asked for before it is not kept.
    private var turn = 0
    static let every: TimeInterval = 60

    private init() {
        let defaults = UserDefaults.standard
        var kept: [Kept] = []
        if let data = defaults.data(forKey: Self.keyByPeer),
           let all = try? JSONDecoder().decode([Kept].self, from: data) {
            kept = all
        } else if let data = defaults.data(forKey: Self.key),
                  let one = try? JSONDecoder().decode(Kept.self, from: data) {
            kept = [one]
        }
        for k in kept {
            readings[k.peer] = Reading(status: VaultStatus.decode(k.json), fetchedAt: k.fetchedAt)
        }
    }

    func reading(_ peer: String) -> Reading { readings[peer] ?? Reading() }

    /// One read of `peer` now. Not while one for it is running.
    func refresh(_ peer: String) async {
        guard !reading(peer).checking else { return }
        let turn = turn
        readings[peer, default: Reading()].checking = true
        defer { if turn == self.turn { readings[peer, default: Reading()].checking = false } }
        let found = await MeshCopyV2Service.base(peer)
        guard turn == self.turn else { return }
        guard let base = found else {
            readings[peer, default: Reading()].lastError = "unreachable"
            return
        }
        let raw: Data = await Task.detached(priority: .utility) {
            guard let pointer = peer.withCString({ p in base.withCString { b in
                VaultStatusFromC(UnsafeMutablePointer(mutating: p), UnsafeMutablePointer(mutating: b))
            } }) else { return Data() }
            defer { free(pointer) }
            return Data(String(cString: pointer).utf8)
        }.value
        guard turn == self.turn else { return }
        let answer = Self.answer(raw)
        if let (status, json) = answer.status {
            let now = Int64(Date().timeIntervalSince1970)
            readings[peer, default: Reading()].status = status
            readings[peer, default: Reading()].fetchedAt = now
            readings[peer, default: Reading()].lastError = nil
            keep(Kept(peer: peer, fetchedAt: now, json: json))
        } else {
            readings[peer, default: Reading()].lastError = answer.error ?? "bad_answer"
        }
    }

    /// Factory Reset: an answer lists the accounts that computer keeps.
    func forgetForReset() {
        turn += 1
        readings = [:]
        UserDefaults.standard.removeObject(forKey: Self.keyByPeer)
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    /// The last good answer per computer, for the next launch. Only
    /// computers still in My Devices are worth keeping; a handful at most.
    private func keep(_ one: Kept) {
        let defaults = UserDefaults.standard
        var all = (defaults.data(forKey: Self.keyByPeer)
            .flatMap { try? JSONDecoder().decode([Kept].self, from: $0) }) ?? []
        all.removeAll { $0.peer == one.peer }
        all.append(one)
        if all.count > 8 { all.removeFirst(all.count - 8) }
        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: Self.keyByPeer)
            defaults.removeObject(forKey: Self.key)
        }
    }

    /// The engine's {"status": …} or {"error": "<code>"}.
    static func answer(_ raw: Data) -> (status: (VaultStatus, Data)?, error: String?) {
        guard let object = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return (nil, nil) }
        if let s = object["status"], let json = try? JSONSerialization.data(withJSONObject: s),
           let status = VaultStatus.decode(json) {
            return ((status, json), nil)
        }
        return (nil, object["error"] as? String)
    }
}
#endif
