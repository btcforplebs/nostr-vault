import Foundation

/// The part of release/v3.5's `FipsNodeRouteLogic` that master needs, under
/// the same names, so code shared by both branches reads the same. The rest
/// (switching the whole mesh over to FIPS Node) is not on master.
enum FipsNodeRouteLogic {
    /// The port a vault serves the mesh on.
    static let meshPort = FipsURL.meshPort

    /// The fd address FIPS derives for an npub, nil for anything not an npub.
    static func fipsAddress(npub: String) -> String? { MeshPortRoute.fipsAddress(npub: npub) }

    /// A FIPS mesh address: fd00::/8, but not Tailscale's.
    static func isFipsAddress(_ text: String) -> Bool { FipsURL.isFipsAddress(text) }
}
