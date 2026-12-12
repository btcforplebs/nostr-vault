import SwiftUI

/// Your devices › More options: everything technical, on one page (§2.2).
/// Connect to my devices (the old Mesh switch, Q2: it turns on by itself
/// with the first device), this device's ID, adding a computer by its web
/// address, and on a phone the meeting points and helper server.
/// Android twin: `ui/screens/devices/DevicesMoreOptions.kt`.
struct DevicesMoreOptions: View {
    @EnvironmentObject var configService: ConfigService
    #if os(iOS)
    @ObservedObject private var mesh = FipsMeshService.shared
    @State private var enabled = FipsMeshSettings.enabled
    @State private var relays = FipsMeshSettings.finderRelays
    @State private var middle = FipsMeshSettings.middleServer
    @State private var newRelay = ""
    @State private var keyNpub: String?
    @State private var showAddByAddress = false

    private var devices: [MeshDevice] { FipsMeshDevices.current(configService.config) }
    private var ownID: String? { mesh.ownMeshNpub ?? keyNpub }

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(get: { enabled }, set: { on in
                    enabled = on
                    mesh.setEnabled(on)
                })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Connect to my devices").font(.appBody)
                        Text(DevicesPageLogic.linkLine(enabled: enabled, running: mesh.status?.running == true, starting: mesh.starting,
                                                       connected: MeshDevicesLogic.inReachCount(devices, peers: mesh.reachedNpubs),
                                                       total: devices.count, blocked: mesh.meshBlocked))
                            .font(.appCaption)
                            .foregroundColor(.secondary)
                    }
                }
                FipsNodeStatusRow()
            } footer: {
                Text("It turns on by itself when you add your first device. Your devices use their own keys for this, never your Nostr key.")
            }
            if let ownID {
                DeviceIDSection(npub: ownID, title: "This device's ID",
                                footer: "For something that can't scan, such as a home box: add this ID there. To add one by its ID here, use Add a device and paste it.")
            }
            Section {
                Button("Add a computer by its web address") { showAddByAddress = true }
                    .buttonStyle(.borderless)
            } footer: {
                Text("For a computer you can only reach at a web address. Over the web it holds your public posts, photos and messages; drafts and private files need Add a device.")
            }
            meetingPoints
            helperServer
            Section {
                Button("Reset connection settings") {
                    FipsMeshSettings.resetAdvanced()
                    relays = FipsMeshSettings.finderRelays
                    middle = FipsMeshSettings.middleServer
                }
                .buttonStyle(.borderless)
            } footer: {
                Text("Changes apply the next time the connection starts.")
            }
        }
        .warmFormBackground()
        .listStyle(.insetGrouped)
        .tint(Color.havenPurple)
        .task {
            guard mesh.ownMeshNpub == nil, keyNpub == nil else { return }
            keyNpub = await Task.detached { FipsMeshService.meshNpubFromKey() }.value
        }
        .sheet(isPresented: $showAddByAddress) {
            AddDesktopVaultSheet().environmentObject(configService)
        }
    }

    private var meetingPoints: some View {
        Section {
            ForEach(relays, id: \.self) { relay in
                Text(relay).font(.appSystem(size: 13, design: .monospaced))
            }
            .onDelete { offsets in
                // At least one: the engine's own defaults carry no offers here.
                guard relays.count - offsets.count >= 1 else { return }
                relays.remove(atOffsets: offsets)
                FipsMeshSettings.finderRelays = relays
            }
            HStack {
                TextField("wss://…", text: $newRelay)
                    .font(.appSystem(size: 13, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .onSubmit(addRelay)
                Button("Add", action: addRelay)
                    .disabled(MeshDevicesLogic.normalizedFinderRelay(newRelay) == nil)
            }
        } header: {
            Text("Meeting points")
        } footer: {
            Text("Your devices leave a note here saying where they are, so the others can find them. These relays see this phone's IP address, as any relay does. Swipe to remove; one must stay.")
        }
    }

    private var helperServer: some View {
        Section {
            Picker("Helper server", selection: Binding(get: { middle }, set: { value in
                middle = value
                FipsMeshSettings.middleServer = value
            })) {
                Text("Public helper servers").tag(MeshMiddleServer.publicSeeds)
                Text("None").tag(MeshMiddleServer.none)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("Helper server")
        } footer: {
            Text("How this phone reaches what isn't one of your devices: photos of people you follow, a browser, and visitors to a spare phone. They never get this phone's address; the helper server does see it. With None, follows' photos load from their web addresses, a browser only connects on the same network, and a spare phone takes no visitors.")
        }
    }

    private func addRelay() {
        guard let relay = MeshDevicesLogic.normalizedFinderRelay(newRelay) else { return }
        if !relays.contains(relay) {
            relays.append(relay)
            FipsMeshSettings.finderRelays = relays
        }
        newRelay = ""
    }
    #else
    @ObservedObject private var mesh = MacFipsMeshService.shared
    @StateObject private var detection = FIPSDetectionService()

    private var devices: [MeshDevice] { configService.config.meshDevices.filter { $0.npub != mesh.ownNpub } }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { mesh.enabled }, set: { mesh.setEnabled($0) })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Connect to my devices").font(.appBody)
                        Text(DevicesPageLogic.linkLine(enabled: mesh.enabled, running: mesh.running, starting: mesh.starting,
                                                       connected: MeshDevicesLogic.inReachCount(devices, peers: mesh.reachedNpubs),
                                                       total: devices.count, blocked: false))
                            .font(.appCaption)
                            .foregroundColor(.secondary)
                    }
                }
                FipsNodeStatusRow()
                if let error = mesh.lastError {
                    Text(error).font(.appCaption).foregroundColor(.red)
                }
            } footer: {
                Text("It turns on by itself when you add your first device. Your devices use their own keys for this, never your Nostr key.")
            }
            if let npub = mesh.ownNpub {
                DeviceIDSection(npub: npub, title: "This device's ID",
                                footer: "For something that can't scan, such as a home box: add this ID there. To add one by its ID here, use Add a device and paste it.")
            }
            MacOtherMeshAppSection(detection: detection)
        }
        .warmFormBackground()
        .groupedFormStyleCompat()
        .onAppear {
            detection.startPolling()
            mesh.loadOwnNpub()
        }
        .onDisappear { detection.stopPolling() }
    }
    #endif
}
