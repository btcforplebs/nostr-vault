import Foundation
#if os(iOS)
import UIKit
#endif

/// The mesh browser's live parts: the built-in node's door, the way a page
/// is read, and My Devices. Apart from the handler, so the handler itself is
/// tested in MediaLogicTests.
extension FipsSchemeHandler {
    nonisolated static var live: Ingress {
        { npub in
            #if os(iOS)
            return await FipsMeshService.shared.siteIngress(meshNpub: npub)
            #else
            return await MacFipsMeshService.shared.siteIngress(meshNpub: npub)
            #endif
        }
    }

    nonisolated static var liveRoute: Route {
        { port in
            #if os(iOS)
            return .onPhone(await FipsNodeLink.shared.presence(), port: port,
                            appOpen: UIApplication.shared.applicationState != .background)
            #else
            return .onMac(linked: FipsNodeLink.shared.node != nil, port: port)
            #endif
        }
    }

    /// Trust the FIPS Node that answers now. The browser asks first.
    static func trustNewNode() async { await FipsNodeLink.shared.forgetPinnedNode() }

    /// My Devices and this device itself, by mesh npub.
    static func ownDevices() -> Set<String> {
        let config = ConfigService.shared.config
        #if os(iOS)
        let devices = FipsMeshDevices.current(config)
        let own = FipsMeshService.shared.ownMeshNpub
        #else
        let devices = config.meshDevices
        let own = MacFipsMeshService.shared.ownNpub
        #endif
        return Set(devices.map(\.npub) + [own].compactMap { $0 })
    }
}
