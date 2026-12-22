import Foundation

/// Where FIPS Node stands on this iPhone, for the pages the mesh browser
/// opens (Logen 2026-12-22): Nostr Vault's built-in node opens them only when
/// FIPS Node isn't installed, except those on My Devices.
///
/// - Installed: iOS says an app opens `fipsnode://` (`canOpenURL`; the
///   scheme is in LSApplicationQueriesSchemes).
/// - Running: the pinned node signed this app's fresh challenge, and a tunnel
///   holds the address its key derives (`FipsNodeLink`). An address on a
///   tunnel alone proves nothing: another VPN can hold an `fd…` one.
///
/// Another app could claim `fipsnode://` too. That only turns "not installed"
/// into "turn it on", so the built-in node stays off; it never makes a
/// stranger's tunnel count as FIPS Node.
enum FipsNodePresence: Equatable {
    case running
    /// Installed, not usable now: said on the page, never a silent fallback.
    case installedNotReady(FipsNodeLinkLogic.State)
    case notInstalled

    static func of(installed: Bool, link: FipsNodeLinkLogic.State) -> FipsNodePresence {
        guard installed else { return .notInstalled }
        if case .connected = link { return .running }
        return .installedNotReady(link)
    }

    /// Hellos asked before "off" is believed: one lost datagram is not a
    /// node that is off.
    static let tries = 3

    /// Whether another hello may change the answer.
    static func worthAskingAgain(_ link: FipsNodeLinkLogic.State) -> Bool {
        switch link {
        case .off, .unknown, .noTunnel: return true
        case .connected, .stopped, .notYours, .tooOld: return false
        }
    }
}

/// How the mesh browser reads one page.
enum MeshPageRoute: Equatable {
    /// FIPS Node's tunnel, any port.
    case fipsNode
    /// Nostr Vault's built-in node, port 80 only.
    case builtIn
    /// Not now: the page says why.
    case blocked(MeshPageBlock)
}

enum MeshPageBlock: Equatable {
    case turnOnFipsNode, fipsNodeStarting, updateFipsNode, otherFipsNode
    /// Another port, and no FIPS Node to carry it.
    case portNeedsFipsNode
    /// The app is not on screen: the built-in node opens no page then.
    case appNotOpen
}

extension MeshPageRoute {
    /// iPhone and iPad. `paired`: the npub is on My Devices. Such a device
    /// shows its page only to the key it paired with, which is the built-in
    /// node's, so its port 80 never goes through FIPS Node.
    /// `appOpen`: the app is not in the background.
    @MainActor
    static func onPhone(paired: Bool, port: Int, node: @MainActor () async -> FipsNodePresence,
                        appOpen: @MainActor () -> Bool) async -> MeshPageRoute {
        if paired, port == FipsURL.meshPort { return appOpen() ? .builtIn : .blocked(.appNotOpen) }
        switch await node() {
        case .running: return .fipsNode
        case .installedNotReady(.noTunnel): return .blocked(.fipsNodeStarting)
        case .installedNotReady(.tooOld): return .blocked(.updateFipsNode)
        case .installedNotReady(.notYours): return .blocked(.otherFipsNode)
        case .installedNotReady: return .blocked(.turnOnFipsNode)
        case .notInstalled:
            guard port == FipsURL.meshPort else { return .blocked(.portNeedsFipsNode) }
            return appOpen() ? .builtIn : .blocked(.appNotOpen)
        }
    }

    /// The Mac, as before: its own engine for port 80, the checked link to
    /// FIPS Node for any other port.
    static func onMac(linked: Bool, port: Int) -> MeshPageRoute {
        if port == FipsURL.meshPort { return .builtIn }
        return linked ? .fipsNode : .blocked(.portNeedsFipsNode)
    }
}
