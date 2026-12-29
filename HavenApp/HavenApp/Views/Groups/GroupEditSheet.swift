import SwiftUI

/// An admin editing a group's name, about, photo and invite only. Save
/// sends one full 9002 on top of the current 39000 (`GroupService.editGroup`);
/// Group info shows the change once the relay's new 39000 comes in.
/// Android twin: ui/screens/groups/GroupEditSheet.kt.
struct GroupEditSheet: View {
    let ref: GroupRef
    @ObservedObject private var groups = GroupService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var details: GroupAdmin.Details
    @State private var uploading = false
    @State private var saving = false
    @State private var failure: String?
    private let original: GroupAdmin.Details

    init(ref: GroupRef) {
        self.ref = ref
        let start = GroupAdmin.details(from: GroupService.shared.states[ref]?.info, ref: ref)
        original = start
        _details = State(initialValue: start)
    }

    var body: some View {
        NavigationStack {
            Form {
                GroupDetailsFields(details: $details, uploading: $uploading)
                if let failure {
                    Section {
                        Label(failure, systemImage: "exclamationmark.circle.fill").foregroundColor(.red)
                    } header: {
                        Text("Not saved")
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(saving)
            .navigationTitle("Edit group")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save", action: save)
                            .disabled(uploading || details == original
                                      || details.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        // Closed while saving, the change still went out.
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        saving = true
        failure = nil
        Task {
            let why = await groups.editGroup(ref, details: details)
            saving = false
            if let why { failure = why } else { dismiss() }
        }
    }
}
