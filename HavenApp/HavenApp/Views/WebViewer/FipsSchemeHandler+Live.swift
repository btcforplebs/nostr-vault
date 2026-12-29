import Foundation
#if os(iOS)
import UIKit
#endif

/// The mesh browser's live parts: the built-in node's door, the way a page
/// is read, and My Devices. Apart from the handler, so the handler itself is
/// tested in MediaLogicTests.
extension FipsSchemeHandler {
    nonisolated static var live: Ingress {
        { npub, port in
            #if os(iOS)
            return await FipsMeshService.shared.siteIngress(meshNpub: npub, port: port)
            #else
            return await MacFipsMeshService.shared.siteIngress(meshNpub: npub, port: port, forPage: InAppBrowser.isOpen)
            #endif
        }
    }

    nonisolated static var liveRoute: Route {
        { npub, port in
            #if os(iOS)
            return await .onPhone(paired: pairedDevices().contains(npub), port: port,
                                  node: { await FipsNodeLink.shared.presence() },
                                  appOpen: { UIApplication.shared.applicationState != .background })
            #else
            return .onMac(linked: FipsNodeLink.shared.node != nil, port: port)
            #endif
        }
    }

    /// Trust the FIPS Node that answers now. The browser asks first.
    static func trustNewNode() async { await FipsNodeLink.shared.forgetPinnedNode() }

    /// My Devices, by mesh npub: only what was paired, never a name.
    static func pairedDevices() -> Set<String> {
        let config = ConfigService.shared.config
        #if os(iOS)
        return Set(FipsMeshDevices.current(config).map(\.npub))
        #else
        return Set(config.meshDevices.map(\.npub))
        #endif
    }

    /// My Devices and this device itself, by mesh npub.
    static func ownDevices() -> Set<String> {
        #if os(iOS)
        let own = FipsMeshService.shared.ownMeshNpub
        #else
        let own = MacFipsMeshService.shared.ownNpub
        #endif
        return pairedDevices().union([own].compactMap { $0 })
    }
}
