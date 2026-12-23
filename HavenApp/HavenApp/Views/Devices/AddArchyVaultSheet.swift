import SwiftUI

/// Your devices › Add a vault on Archy: scan (or paste) the code from the
/// vault's own setup page, name it, add. Archy's own pairing code is refused:
/// it signs in to the whole box.
struct AddArchyVaultSheet: View {
    @EnvironmentObject var configService: ConfigService
    @Environment(\.dismiss) private var dismiss
    @State private var setup: ArchySetup?
    @State private var scanning = false
    @State private var name = ""
    @State private var adding = false
    @State private var line: String?

    var body: some View {
        #if os(iOS)
        NavigationStack {
            form
                .navigationTitle("Add a vault on Archy")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { addButton }
                }
        }
        .interactiveDismissDisabled(adding)
        #else
        VStack(spacing: 0) {
            HStack {
                Text("Add a vault on Archy").font(.appSystem(size: 15, weight: .semibold))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                addButton.keyboardShortcut(.defaultAction)
            }
            .padding(14)
            Divider()
            form
        }
        .frame(minWidth: 480, minHeight: 440)
        #endif
    }

    private var addButton: some View {
        Button("Add", action: add).disabled(setup == nil || adding)
    }

    private var form: some View {
        Form {
            if let setup {
                found(setup)
            } else {
                codeSection
            }
            if let line {
                Section { Text(line).font(.appCaption).foregroundColor(.orange) }
            }
        }
        .warmFormBackground()
        .groupedFormStyleCompat()
    }

    private var codeSection: some View {
        Section {
            if scanning {
                PairScanView(title: "Scan the code on the vault's setup page",
                             validate: { if case .failure(let why) = ArchySetup.parse($0) { return why.message } else { return nil } },
                             onCancel: { scanning = false },
                             onCode: read)
            } else {
                Button { scanning = true } label: {
                    Label("Scan the code", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(.borderless)
            }
            Button(action: paste) {
                Label("Paste the link instead", systemImage: "doc.on.clipboard")
            }
            .buttonStyle(.borderless)
        } footer: {
            Text("On your Archy box, open Nostr Vault and choose to add a device. FIPS Node must be on here, with your box added in it.")
        }
    }

    @ViewBuilder
    private func found(_ setup: ArchySetup) -> some View {
        Section {
            LabeledContent("Name") {
                TextField("Archy vault", text: $name).multilineTextAlignment(.trailing)
            }
            if adding {
                HStack { ProgressView(); Text("Reaching the box through FIPS Node…").foregroundColor(.secondary) }
            } else {
                Button("Use another code") { self.setup = nil; line = nil }
                    .buttonStyle(.borderless)
            }
        } footer: {
            Text("This device copies with the vault through FIPS Node only. Your Nostr key never leaves this device.")
        }
        .disabled(adding)
        DeviceIDSection(npub: setup.link.nodeNpub, title: "Your box's FIPS ID",
                        footer: setup.host.map { "If the box can't be reached, add this ID in FIPS Node. At home its address is \($0)." }
                            ?? "If the box can't be reached, add this ID in FIPS Node.")
    }

    private func read(_ text: String) {
        scanning = false
        switch ArchySetup.parse(text) {
        case .success(let found):
            setup = found
            line = nil
        case .failure(let why):
            line = why.message
        }
    }

    private func paste() {
        #if os(iOS)
        read(UIPasteboard.general.string ?? "")
        #else
        read(NSPasteboard.general.string(forType: .string) ?? "")
        #endif
    }

    private func add() {
        guard let setup, !adding else { return }
        adding = true
        line = nil
        Task {
            let why = await ArchyVaultAdd.add(setup, name: name, config: configService)
            adding = false
            guard let why else { return dismiss() }
            line = why.message
            // A code that can't work again: back to the scanner.
            if why == .wrongCode || why == .expired || why == .badProof || why == .refused { self.setup = nil }
        }
    }
}

/// An Archy vault's page: how it's reached, and its IDs.
struct ArchyVaultSection: View {
    let link: ArchyVaultLink

    var body: some View {
        Section {
            LabeledContent("Reached through", value: "FIPS Node")
            LabeledContent("Port", value: String(link.port))
        } footer: {
            Text("If this device was removed on the vault's setup page, or the box got a new FIPS ID, scan a new code with Add a vault on Archy.")
        }
        DeviceIDSection(npub: link.nodeNpub, title: "Your box's FIPS ID")
    }
}
