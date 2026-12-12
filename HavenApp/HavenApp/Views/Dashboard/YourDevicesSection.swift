import SwiftUI

/// Vault Dashboard › Your devices: one row that opens the Your devices page
/// (DevicesPage), with how many are linked and connected. The rows and the
/// Mesh link left the dashboard; the Devices tile waits on the dashboard
/// redesign (NV_V35_DEVICES_DASHBOARD_FLOW §2.1, build step 4).
/// Android: YourDevicesCard.
struct YourDevicesSection: View {
    @EnvironmentObject var configService: ConfigService
    #if os(iOS)
    @ObservedObject private var mesh = FipsMeshService.shared
    #else
    @ObservedObject private var mesh = MacFipsMeshService.shared
    #endif
    /// The dashboard's Mac line; kept for the Devices tile (step 4).
    let macDetail: String

    private var devices: [MeshDevice] {
        #if os(iOS)
        FipsMeshDevices.current(configService.config)
        #else
        configService.config.meshDevices.filter { $0.npub != mesh.ownNpub }
        #endif
    }

    var body: some View {
        let devices = devices
        let connected = devices.filter { DeviceLive.connected($0.npub) == true }.count
        DashboardSection(title: "Your devices") {
            DashboardRowLink(icon: "laptopcomputer.and.iphone", title: "Your devices",
                             detail: devices.isEmpty ? "Add your computer or your other phones. Two scans."
                                 : "\(devices.count) linked · \(connected) connected",
                             state: connected > 0 ? .done : .info) {
                DevicesPage().settingsPage("Your devices")
            }
        }
    }
}
