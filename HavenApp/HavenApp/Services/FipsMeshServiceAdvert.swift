import Foundation

/// Whether the iPhone's built-in node posts its public ad (kind 37195) on
/// the finder relays. Paired devices find this phone by it, so with any
/// paired it stays. With none, nobody needs it: it would only tell relays
/// this phone's mesh key and when it is online (Tron's R3, 2026-12-22).
///
/// Pairing a first device doesn't need it either: the hellos are kind 21195
/// on the finder relays (MeshPairingHello), and once the device is on the
/// list the engine starts again with it (`myDevicesChanged`), ad on.
enum FipsMeshServiceAdvert {
    /// `options` with the engine's `no_advert` set when no device is paired. `browserRelay`: a browser vault is set up, which finds this
    /// phone too, even one kept for another account and so not in the list.
    static func applied(to options: [String: Any], browserRelay: Bool) -> [String: Any] {
        let own = options["own_devices"] as? [String] ?? []
        guard own.isEmpty, !browserRelay else { return options }
        var out = options
        out["no_advert"] = true
        return out
    }
}
