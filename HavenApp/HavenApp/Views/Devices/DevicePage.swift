import SwiftUI

/// One device's page, the same layout for every kind (RESEARCH
/// NV_V35_DEVICES_DASHBOARD_FLOW §2.3): name, kind and status; its copy;
/// what waits to go to it; what a computer is doing; its web address and
/// public lists; one Remove; its ID last. Parts show only when they apply.
/// Replaces the mesh device page and the desktop Vault page, so a computer
/// is removed once. Android twin: `ui/screens/devices/DeviceScreen.kt`.
struct DevicePage: View {
    /// `DevicesPageLogic.Entry.id`: the mesh address, or "vault:<id>".
    let entryID: String
    @EnvironmentObject var configService: ConfigService
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    /// What the name field was filled with: closing the page renames only
    /// when the field changed (Tron should-fix 2 on #3546).
    @State private var filledName = ""
    /// The newest published lists, read when the page opens. A list missing
    /// here didn't load: its switches stay off limits.
    @State private var lists: [DesktopVaultList: [[String]]] = [:]
    @State private var loading = true
    @ObservedObject private var copy = MeshCopyV2Service.shared
    #if os(iOS)
    @ObservedObject private var mesh = FipsMeshService.shared
    #else
    @ObservedObject private var mesh = MacFipsMeshService.shared
    #endif

    private var entry: DevicesPageLogic.Entry? {
        #if os(iOS)
        DevicesPageLogic.entries(devices: FipsMeshDevices.current(configService.config),
                                 vaults: configService.config.desktopVaultsInEffect).first { $0.id == entryID }
        #else
        DevicesPageLogic.entries(devices: configService.config.meshDevices,
                                 vaults: configService.config.archyVaults).first { $0.id == entryID }
        #endif
    }

    var body: some View {
        page
            .onAppear {
                name = entry?.name ?? ""
                filledName = name
            }
            .onDisappear { rename() }
            .task(id: entry?.vault?.id) { await loadLists() }
    }

    @ViewBuilder
    private var sections: some View {
        if let entry {
            Section {
                LabeledContent("Name") {
                    // A Mac form draws a field's title beside it: hidden, the kind is only the hint.
                    TextField(entry.kind.label, text: $name, prompt: Text(entry.kind.label))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .onSubmit(rename)
                }
                LabeledContent("Kind", value: entry.kind.label)
                LabeledContent("Status") {
                    DeviceStatusLabel(status: DeviceLive.status(entry.peer, connected: DeviceLive.connected(entry.meshNpub),
                                                                adverts: [], checked: false))
                }
            } footer: {
                Text(entry.kind.blurb)
            }
            if entry.kind.copies, let device = entry.device, entry.kind != .sparePhone {
                DeviceCopyingSection(device: device)
            }
            if let vault = entry.vault, let archy = vault.archy {
                DeviceCopyingSection(device: MeshDevice(npub: archy.peer, name: vault.displayName, role: .mac))
                ArchyVaultSection(link: archy)
            }
            #if os(iOS)
            switch entry.kind {
            case .sparePhone: HomeVaultSection()
            case .browser: BrowserRelaySection()
            default: EmptyView()
            }
            if let vault = entry.vault, vault.archy == nil {
                DeviceWebSyncSection(vault: vault)
            }
            if entry.kind == .computer || entry.kind == .homeBox, let device = entry.device {
                Section {
                    DesktopVaultStatusCard(peer: device)
                } header: {
                    Text("What it's doing")
                }
            }
            if let vault = entry.vault, vault.archy == nil {
                DeviceWebAddressSection(vault: vault, lists: lists, loading: loading)
                DesktopVaultListedSection(vault: vault, lists: $lists, loading: loading,
                                          onRetry: { Task { await loadLists() } })
            }
            #endif
            DeviceRemoveSection(entry: entry, onRemoved: { dismiss() },
                                onListsChanged: { Task { await loadLists() } })
            if let npub = entry.meshNpub {
                DeviceIDSection(npub: npub, title: "This device's ID")
            }
        } else {
            Text("This device was removed.")
                .foregroundColor(.secondary)
        }
    }

    #if os(iOS)
    private var page: some View {
        List { sections }
            .warmFormBackground()
            .listStyle(.insetGrouped)
            .tint(Color.havenPurple)
    }
    #else
    private var page: some View {
        Form { sections }
            .warmFormBackground()
            .groupedFormStyleCompat()
    }
    #endif

    /// Blank goes back to the kind; a computer's Vault takes the name too.
    /// Nothing happens unless the field was changed.
    private func rename() {
        guard let entry else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != filledName.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        filledName = trimmed
        if let device = entry.device, trimmed != device.name {
            #if os(iOS)
            FipsMeshDevices.rename(device, to: trimmed, config: configService)
            #else
            var renamed = device
            renamed.name = trimmed
            configService.config.meshDevices = MeshDevicesLogic.adding(renamed, to: configService.config.meshDevices)
            configService.save()
            #endif
        }
        if let vault = entry.vault, trimmed != vault.name {
            let renamed = DesktopVaultsEditing.renaming(vault.id, to: trimmed, in: configService.config.desktopVaultsInEffect)
            configService.editDesktopVaults { $0.setDesktopVaults(renamed) }
        }
    }

    private func loadLists() async {
        guard entry?.vault != nil else {
            loading = false
            return
        }
        loading = true
        for list in DesktopVaultList.allCases {
            if let tags = await DesktopVaultListEdit.current(list) { lists[list] = tags }
        }
        loading = false
    }
}

/// A device's ID with Copy, small, at the bottom of its page and in More
/// options ("This device's ID").
struct DeviceIDSection: View {
    let npub: String
    let title: String
    var footer: String?
    @State private var copied = false

    var body: some View {
        Section {
            Text(npub)
                .font(.appSystem(size: 12, design: .monospaced))
                .foregroundColor(.secondary)
                .textSelection(.enabled)
            Button {
                #if os(iOS)
                UIPasteboard.general.string = npub
                #else
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(npub, forType: .string)
                #endif
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.appBody)
            }
            .buttonStyle(.borderless)
        } header: {
            Text(title)
        } footer: {
            if let footer { Text(footer) }
        }
    }
}
