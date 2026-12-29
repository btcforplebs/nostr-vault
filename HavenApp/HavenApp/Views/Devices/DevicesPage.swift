import SwiftUI

/// Vault Mesh (was Your devices): the one page for your own devices (RESEARCH
/// NV_V35_DEVICES_DASHBOARD_FLOW §2.2). One list, where a desktop Vault is
/// just a computer; every row opens that device's page (DevicePage); one Add
/// a device; "This phone" / "This computer"; the plumbing under More
/// options. Replaces Settings › Your Devices, Mesh and Desktop Vaults.
/// Android twin: `ui/screens/devices/DevicesScreen.kt`.
struct DevicesPage: View {
    @EnvironmentObject var configService: ConfigService
    @State private var showPair = false
    @State private var pairing = MeshForPairing()
    @State private var showMore = false
    @State private var showArchy = false
    /// The own devices the owner's newest 10063 lists by their domain.
    @State private var publicOnWeb: Set<String> = []
    /// What the last drag's republish said, when it didn't all go out.
    @State private var orderLine: String?
    @ObservedObject private var copy = MeshCopyV2Service.shared
    #if os(iOS)
    @ObservedObject private var mesh = FipsMeshService.shared
    @ObservedObject private var homeVault = HomeVaultSender.shared
    /// Each device's advert on the meeting points: "Last seen …".
    @StateObject private var model = MyDevicesPanelModel()
    #else
    @ObservedObject private var mesh = MacFipsMeshService.shared
    @State private var opened: DevicesPageLogic.Entry?
    #endif

    static let addFooter = "One shows a code, the other scans it. Your Nostr key never leaves this device."

    private var entries: [DevicesPageLogic.Entry] {
        #if os(iOS)
        DevicesPageLogic.entries(devices: FipsMeshDevices.current(configService.config),
                                 vaults: configService.config.desktopVaultsInEffect)
        #else
        DevicesPageLogic.entries(devices: configService.config.meshDevices.filter { $0.npub != mesh.ownNpub },
                                 vaults: configService.config.archyVaults)
        #endif
    }

    var body: some View {
        content
            .sheet(isPresented: $showPair, onDismiss: {
                if pairing.closes(meshOn: meshOn) { mesh.setEnabled(false) }
            }) {
                PairDeviceView(onLinked: { pairing.didLink() }).environmentObject(configService)
            }
            .sheet(isPresented: $showArchy) {
                AddArchyVaultSheet().environmentObject(configService)
            }
            // Only the server lists, not all of NostrService: it changes often.
            .onReceive(NostrService.shared.$serverLists) { lists in
                let owner = Bech32.decode(configService.config.ownerNpub)?.hexString.lowercased() ?? ""
                publicOnWeb = YourDevicesLogic.publicOnWeb(serverList: lists[owner] ?? [],
                                                           domains: MeshCopyV2Service.peerDomains())
            }
    }

    /// The link turns itself on with the first device (Q2): adding one turns
    /// it on, as pairing always has. It goes off in More options, or here
    /// when nothing was added and it was off before.
    private func add() {
        if pairing.opens(meshOn: meshOn) { mesh.setEnabled(true) }
        showPair = true
    }

    private var meshOn: Bool {
        #if os(iOS)
        FipsMeshSettings.enabled
        #else
        mesh.enabled
        #endif
    }

    private func row(_ entry: DevicesPageLogic.Entry) -> some View {
        DeviceListRow(kind: entry.kind, name: entry.name, status: status(entry),
                      detail: DevicesPageLogic.detail(entry.kind, copiedAt: DeviceLive.copiedAt(entry.peer),
                                                      waiting: waiting(entry), now: Int(Date().timeIntervalSince1970)),
                      isPublicOnWeb: entry.meshNpub.map(publicOnWeb.contains) ?? false)
    }

    private var addSection: some View {
        Section {
            Button(action: add) {
                Label("Add a device", systemImage: "plus.circle.fill")
                    .font(.appBody)
                    .foregroundColor(.accentText)
            }
            .buttonStyle(.borderless)
            Button { showArchy = true } label: {
                Label("Add a vault on Archy", systemImage: "server.rack")
                    .font(.appBody)
                    .foregroundColor(.accentText)
            }
            .buttonStyle(.borderless)
        } footer: {
            Text(Self.addFooter)
        }
    }

    @ViewBuilder
    private var emptyLine: some View {
        if entries.isEmpty {
            Text("No devices yet. Add your computer, your other phones or a spare phone.")
                .font(.appCaption)
                .foregroundColor(.secondary)
        }
    }

    #if os(iOS)
    private var content: some View {
        let entries = entries
        return List {
            Section {
                emptyLine
                ForEach(entries) { entry in
                    NavigationLink {
                        DevicePage(entryID: entry.id).settingsPage(entry.name)
                    } label: {
                        row(entry)
                    }
                }
                .onMove { move(entries, from: $0, to: $1) }
            } footer: {
                if let orderLine {
                    Text(orderLine).foregroundColor(.orange)
                } else if entries.filter({ $0.vault != nil }).count > 1 {
                    Text("Drag to set the order of your computers. The first comes first in your public lists.")
                }
            }
            addSection
            ThisDeviceSection()
            NsitePhoneHostSection()
            Section {
                NavigationLink {
                    DevicesMoreOptions().settingsPage("More options")
                } label: {
                    Text("More options").font(.appBody)
                }
            }
        }
        .warmFormBackground()
        .listStyle(.insetGrouped)
        .tint(Color.havenPurple)
        .toolbar {
            if entries.filter({ $0.vault != nil }).count > 1 { EditButton() }
        }
        .onAppear { mesh.refresh() }
        .task(id: entries.compactMap(\.meshNpub).joined(separator: ",")) {
            while !Task.isCancelled {
                await model.refresh(entries.compactMap(\.device))
                try? await Task.sleep(for: .seconds(MyDevicesPanelModel.refreshEvery))
            }
        }
    }

    private func status(_ entry: DevicesPageLogic.Entry) -> DevicesPageLogic.Status {
        DeviceLive.status(entry.peer, connected: DeviceLive.connected(entry.meshNpub),
                          adverts: entry.meshNpub.flatMap { model.adverts[$0] } ?? [], checked: model.checked)
    }

    /// What waits for the spare phone this phone sends to.
    private func waiting(_ entry: DevicesPageLogic.Entry) -> Int? {
        guard entry.kind == .sparePhone, let vault = homeVault.homeVault,
              vault.ownerHex == NostrService.shared.activeHexPubkey, vault.meshNpub == entry.meshNpub else { return nil }
        return homeVault.queue.count
    }

    /// A drag sets the computers' order, which is their order in the public
    /// lists; only the lists whose entries move are republished.
    private func move(_ entries: [DevicesPageLogic.Entry], from source: IndexSet, to destination: Int) {
        var moved = entries
        moved.move(fromOffsets: source, toOffset: destination)
        guard let ids = DevicesPageLogic.vaultOrder(after: moved, before: entries) else { return }
        let vaults = configService.config.desktopVaultsInEffect
        let next = ids.enumerated().compactMap { index, id -> DesktopVault? in
            guard var vault = vaults.first(where: { $0.id == id }) else { return nil }
            vault.order = index
            return vault
        }
        configService.editDesktopVaults { $0.setDesktopVaults(next) }
        orderLine = nil
        DesktopVaultListEdit.reorder(vaults: next) { line in
            orderLine = line.map { "Order saved here, but a list wasn't changed: \($0)" }
        }
    }
    #else
    private var content: some View {
        Form {
            Section {
                emptyLine
                ForEach(entries) { entry in
                    Button { opened = entry } label: {
                        HStack {
                            row(entry)
                            Image(systemName: "chevron.right").foregroundColor(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Your devices")
            }
            addSection
            ThisDeviceSection()
            FipsNodeLinkSection()
            NsiteHostSection()
            Section {
                Button { showMore = true } label: {
                    HStack {
                        Text("More options").font(.appBody)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundColor(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .warmFormBackground()
        .groupedFormStyleCompat()
        .onAppear {
            mesh.loadOwnNpub()
            mesh.refresh()
        }
        .sheet(item: $opened) { entry in
            DevicesMacSheet(title: entry.name) { DevicePage(entryID: entry.id) }
                .environmentObject(configService)
        }
        .sheet(isPresented: $showMore) {
            DevicesMacSheet(title: "More options") { DevicesMoreOptions() }
                .environmentObject(configService)
        }
    }

    private func status(_ entry: DevicesPageLogic.Entry) -> DevicesPageLogic.Status {
        DeviceLive.status(entry.peer, connected: DeviceLive.connected(entry.meshNpub), adverts: [], checked: false)
    }

    private func waiting(_ entry: DevicesPageLogic.Entry) -> Int? { nil }
    #endif
}

#if os(macOS)
/// A device's page or More options over the Mac's Settings, with Done.
struct DevicesMacSheet<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.appSystem(size: 15, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
            Divider()
            content()
        }
        .frame(minWidth: 480, minHeight: 440)
    }
}
#endif
