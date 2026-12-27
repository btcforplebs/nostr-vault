import SwiftUI

/// Settings › Relays › Advanced (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md
/// §4): the edge cases, none needed for a working account. Relays used only on
/// this device (look-ups, Search and Import, never published), Blocked relays
/// (published as your blocked list), Check well-known relays for messages
/// (`WellKnownRelaysSection`, kept by the engine), a changed certificate on one of your
/// relays, and Start over with recommended relays. Edits the Relays page's
/// draft, except Blocked relays, the messages switch and the certificate, which
/// act at once. Replaces the old grid (RelayMatrixView's Advanced toggle). Twin of
/// web `settings/RelaysAdvanced.jsx` (#3508) and Android `RelaysAdvancedScreen.kt`.
struct RelaysAdvancedView: View {
    typealias A = RelaysPageLogic.Advanced

    /// This device's only relays: App defaults in the draft.
    let rows: [RelayDraft.Row]
    let searchEmpty: Bool
    let blocked: [String]
    let refusedCertificates: [String]
    let toggle: (String, RelayMatrix.Job) -> Void
    let useDefaultSearch: () -> Void
    let unblock: (String) -> Void
    let trust: (String) -> Void
    let startOver: () -> Void
    var locked = false
    var readOnly = false

    @Environment(\.dismiss) private var dismiss
    @State private var confirmingStartOver = false

    private var deviceRows: [RelayDraft.Row] { rows.filter { $0.entry.section == .defaults && !$0.removed } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(deviceRows) { row in deviceRow(row) }
                    if searchEmpty {
                        HStack {
                            Text(A.noSearch).font(.appCaption).foregroundColor(.orange)
                            Spacer(minLength: 8)
                            Button(A.useDefault, action: useDefaultSearch)
                                .buttonStyle(.bordered).controlSize(.small).disabled(locked)
                        }
                    }
                } header: {
                    Text(A.device)
                } footer: {
                    Text(A.deviceFooter)
                }

                Section {
                    if blocked.isEmpty { Text(A.blockedEmpty).font(.appCaption).foregroundColor(.secondary) }
                    ForEach(blocked, id: \.self) { url in
                        HStack {
                            Image(systemName: "nosign").foregroundColor(.red).accessibilityHidden(true)
                            Text(RelayMatrix.label(url)).font(.appBody).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            if !readOnly {
                                Button(A.unblock) { unblock(url) }
                                    .controlSize(.small)
                                    .accessibilityLabel("\(A.unblock) \(RelayMatrix.label(url))")
                            }
                        }
                    }
                } header: {
                    Text(A.blocked)
                } footer: {
                    Text(A.blockedFooter)
                }

                WellKnownRelaysSection()

                if !refusedCertificates.isEmpty {
                    Section(A.certificate) {
                        ForEach(refusedCertificates, id: \.self) { hostPort in
                            VStack(alignment: .leading, spacing: 8) {
                                Label {
                                    Text(A.certificateText(hostPort)).font(.appBody)
                                } icon: {
                                    Image(systemName: "lock.trianglebadge.exclamationmark.fill").foregroundColor(.red)
                                }
                                Button(A.trust) { trust(hostPort) }
                                    .buttonStyle(.borderedProminent).tint(.havenPurple).controlSize(.small)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                if !readOnly {
                    Section {
                        Button(A.startOver, role: .destructive) { confirmingStartOver = true }
                            .disabled(locked)
                    }
                }
            }
            .groupedFormStyleCompat()
            .navigationTitle(A.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog(A.startOver, isPresented: $confirmingStartOver, titleVisibility: .hidden) {
                Button(A.startOverButton, role: .destructive) {
                    startOver()
                    dismiss()
                }
                Button(RelaysPageLogic.Health.cancel, role: .cancel) {}
            } message: {
                Text(A.startOverConfirm)
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    /// A relay of this device only: what it's used for, with Search and Import switchable here.
    private func deviceRow(_ row: RelayDraft.Row) -> some View {
        let lookups = !row.jobs.isDisjoint(with: [.read, .write, .dms])
        return VStack(alignment: .leading, spacing: 6) {
            Text(RelayMatrix.label(row.url)).font(.appBody).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 6) {
                if lookups { pill(A.lookups, on: true, action: nil) }
                pill(RelayMatrix.Job.search.title, on: row.has(.search)) { toggle(row.id, .search) }
                pill(RelayMatrix.Job.importing.title, on: row.has(.importing)) { toggle(row.id, .importing) }
            }
        }
        .padding(.vertical, 2)
    }

    private func pill(_ title: String, on: Bool, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            Text(title)
                .font(.appCaption.weight(.semibold))
                .foregroundColor(on ? .white : .secondary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(on ? Color.havenPurple : Color.secondary.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .disabled(action == nil || locked || readOnly)
        .accessibilityLabel(title)
        .accessibilityValue(on ? "On" : "Off")
    }
}
