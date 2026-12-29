import Foundation

/// What NearbyLink needs from the mesh engine. The live one is libnvfips;
/// NearbyLink never starts or stops the engine, it only follows it.
protocol NearbyEngine: AnyObject {
    /// Running, its MESH npub (never the account key), and its direct peers.
    func status() -> NearbyEngineStatus
    /// The engine's bound UDP port (NvFipsUdpPort). Blocks up to 2 s.
    func udpPort() -> UInt16?
    /// NvFipsConnect: 0, or a negative code. Blocks up to 10 s.
    func connect(npub: String, address: String) -> Int32
    /// NvFipsConnectLocal: a private IPv4 on a hotspot/LAN. 0, or a negative code.
    func connectLocal(npub: String, address: String) -> Int32
}

struct NearbyEngineStatus: Decodable, Equatable {
    var running: Bool
    var npub: String?
    var peers: [String]?
    /// Seconds since the engine started; a drop means it restarted.
    var uptime_s: UInt64?

    static let stopped = NearbyEngineStatus(running: false, npub: nil, peers: nil, uptime_s: nil)
}

final class LiveNearbyEngine: NearbyEngine {
    func status() -> NearbyEngineStatus {
        #if os(macOS)
        // Up only to read a page: this Mac must not advertise itself for it.
        if MacPageEngine.isUp { return .stopped }
        #endif
        guard let raw = NvFipsStatusJSON() else { return .stopped }
        defer { NvFipsFreeString(raw) }
        return (try? JSONDecoder().decode(NearbyEngineStatus.self, from: Data(String(cString: raw).utf8))) ?? .stopped
    }

    func udpPort() -> UInt16? {
        let p = NvFipsUdpPort()
        return p > 0 && p <= Int32(UInt16.max) ? UInt16(p) : nil
    }

    func connect(npub: String, address: String) -> Int32 {
        NvFipsConnect(npub, address)
    }

    func connectLocal(npub: String, address: String) -> Int32 {
        NvFipsConnectLocal(npub, address)
    }
}
