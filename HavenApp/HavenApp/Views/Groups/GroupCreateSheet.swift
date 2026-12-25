import SwiftUI

/// "Create a group" (Logen 2026-12-03 "do it all in vault"): pick the
/// relay (gang.nostrvault.app unless you type another), then name, about,
/// photo and invite only. Create sends a 9007, then the details as a full
/// 9002 (`GroupService.createGroup`). A relay that won't let this account
/// create shows its own words. Android twin: ui/screens/groups/GroupCreateSheet.kt.
struct GroupCreateSheet: View {
    /// Called with the new group; the inbox opens its chat.
    var onCreated: (GroupRef) -> Void
    @ObservedObject private var groups = GroupService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var relay = GroupAdmin.defaultRelay
    @State private var details = GroupAdmin.Details(name: "", about: "", picture: "", closed: false)
    @State private var uploading = false
    @State private var creating = false
    @State private var failure: String?
    /// The group was made but its details weren't taken.
    @State private var partial: (ref: GroupRef, why: String)?

    private var relayProblem: String? {
        let r = relay.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !r.isEmpty else { return nil }
        if case .failure(let error) = GroupRef.normalizeRelay(r, allowLoopbackWS: GroupService.allowLoopback) {
            return GroupJoinSheet.explain(error)
        }
        return nil
    }

    private var canCreate: Bool {
        groups.canSign && !creating && !uploading && relayProblem == nil
            && !relay.trimmingCharacters(in: .whitespaces).isEmpty
            && !details.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("wss://relay", text: $relay)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    if relay != GroupAdmin.defaultRelay {
                        Button("Use \(GroupRef(relayURL: GroupAdmin.defaultRelay, groupId: "-").host)") {
                            relay = GroupAdmin.defaultRelay
                        }
                    }
                } header: {
                    Text("Relay")
                } footer: {
                    if let relayProblem {
                        Text(relayProblem).foregroundColor(.red)
                    } else {
                        Text("The group lives on this relay. Only people the relay allows can create groups there.")
                    }
                }
                GroupDetailsFields(details: $details, uploading: $uploading)
                if let failure {
                    Section {
                        Label(failure, systemImage: "exclamationmark.circle.fill").foregroundColor(.red)
                    } header: {
                        Text("Not created")
                    }
                }
                if let partial {
                    Section {
                        Text("The group was created, but the relay didn't take its details: \(partial.why) You can set them later in Group info.")
                        Button("Open the group") { finish(partial.ref) }
                    }
                }
                if !groups.canSign {
                    Section { Text(GroupService.readOnly).foregroundColor(.secondary) }
                }
            }
            .formStyle(.grouped)
            .disabled(creating)
            .interactiveDismissDisabled(creating)
            .navigationTitle("Create a group")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Once Create is tapped the relay is asked at once, so closing can't take it back.
                    Button("Cancel") { dismiss() }.disabled(creating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if creating {
                        ProgressView()
                    } else if partial == nil {
                        Button("Create", action: create).disabled(!canCreate)
                    }
                }
            }
        }
        // Closed while creating, the group was still made.
        .interactiveDismissDisabled(creating)
    }

    private func create() {
        creating = true
        failure = nil
        Task {
            let result = await groups.createGroup(relay: relay, details: details)
            creating = false
            switch result {
            case .created(let ref): finish(ref)
            case .createdWithoutDetails(let ref, let why): partial = (ref, why)
            case .failed(let why): failure = why
            }
        }
    }

    private func finish(_ ref: GroupRef) {
        dismiss()
        onCreated(ref)
    }
}
