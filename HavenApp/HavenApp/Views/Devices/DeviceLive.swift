import Foundation

/// The page's status for one device, from what this device knows now: the
/// running link (connected or not), a copy under way, and the device's last
/// advert (when it was last seen). Shared by Your devices, a device's page
/// and the iPad panel so all three say the same thing.
@MainActor
enum DeviceLive {
    static func status(_ npub: String?, connected: Bool?, adverts: [MyDevicesStatus.Advert], checked: Bool) -> DevicesPageLogic.Status {
        let copy = MeshCopyV2Service.shared
        let now = Int(Date().timeIntervalSince1970)
        let copying = npub != nil && copy.syncState.running == npub
        var percent: Int?
        if copying, let p = copy.progress, p.bytes.total > 0 {
            percent = Int(min(100, max(0, p.bytes.done * 100 / p.bytes.total)))
        }
        let seen = MyDevicesStatus.status(adverts: adverts, now: now, connected: false, checked: checked).lastSeen
        return DevicesPageLogic.status(connected: connected, copyingPercent: percent, copying: copying,
                                       lastSeen: seen ?? npub.flatMap { copy.syncState.lastAt[$0] }, now: now)
    }

    /// When this device last copied from `npub`.
    static func copiedAt(_ npub: String?) -> Int? {
        npub.flatMap { MeshCopyV2Service.shared.syncState.lastAt[$0] }
    }

    /// Whether the link reaches `npub` now; nil while the link is off.
    static func connected(_ npub: String?) -> Bool? {
        guard let npub else { return nil }
        #if os(iOS)
        return FipsMeshService.shared.reach(npub)?.reached
        #else
        let mesh = MacFipsMeshService.shared
        return mesh.running ? mesh.reachedNpubs.contains(npub) : nil
        #endif
    }
}
