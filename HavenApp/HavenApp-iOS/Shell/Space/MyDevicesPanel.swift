import SwiftUI

/// Your space › My devices: the same rows and words as the Your devices
/// page (DeviceListRow): "Connected", "Last seen …" from each device's
/// advert on the meeting points (MyDevicesStatus), "Copying… 40%". A row
/// opens that device's page. Twin of the web's desktop/space/MyDevices.jsx.
struct MyDevicesPanel: View {
    @EnvironmentObject var configService: ConfigService
    @ObservedObject private var mesh = FipsMeshService.shared
    @ObservedObject private var copy = MeshCopyV2Service.shared
    @StateObject private var model = MyDevicesPanelModel()
    @State private var showPairing = false
    @State private var opened: DevicesPageLogic.Entry?

    private var entries: [DevicesPageLogic.Entry] {
        DevicesPageLogic.entries(devices: model.devices(configService.config),
                                 vaults: configService.config.desktopVaultsInEffect)
    }

    var body: some View {
        let entries = entries
        VStack(alignment: .leading, spacing: 10) {
            if entries.isEmpty {
                Text("No devices yet. Add your computer, your other phones or a spare phone with two scans.")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(entries) { entry in
                    Button { opened = entry } label: { row(entry) }
                        .buttonStyle(.plain)
                }
                if model.checking && !model.checked {
                    Text("Checking…").font(.appSystem(size: 12)).foregroundColor(.secondary)
                }
            }
            // The same two-scan pairing as the Your devices page.
            Button { showPairing = true } label: {
                Label("Add a device", systemImage: "plus.circle.fill")
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.accentText)
            }
            .buttonStyle(.plain)
        }
        .sheet(isPresented: $showPairing) {
            PairDeviceView().environmentObject(configService)
        }
        .sheet(item: $opened) { entry in
            NavigationStack {
                DevicePage(entryID: entry.id)
                    .settingsPage(entry.name)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { opened = nil }.foregroundColor(.accentText)
                        }
                    }
            }
            .environmentObject(configService)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .task(id: entries.compactMap(\.meshNpub).joined(separator: ",")) {
            // On screen: look now, then every few minutes.
            while !Task.isCancelled {
                await model.refresh(model.devices(configService.config))
                try? await Task.sleep(for: .seconds(MyDevicesPanelModel.refreshEvery))
            }
        }
    }

    private func row(_ entry: DevicesPageLogic.Entry) -> some View {
        DeviceListRow(kind: entry.kind, name: entry.name,
                      status: DeviceLive.status(entry.meshNpub, connected: DeviceLive.connected(entry.meshNpub),
                                                adverts: entry.meshNpub.flatMap { model.adverts[$0] } ?? [],
                                                checked: model.checked),
                      detail: DevicesPageLogic.detail(entry.kind, copiedAt: DeviceLive.copiedAt(entry.meshNpub),
                                                      waiting: nil, now: Int(Date().timeIntervalSince1970)))
            .contentShape(Rectangle())
    }
}
