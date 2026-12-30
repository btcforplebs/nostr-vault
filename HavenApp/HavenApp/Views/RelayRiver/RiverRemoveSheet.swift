import SwiftUI

/// Asks before a card's relay leaves your lists, and names what stops. The
/// last relay of a kind stays: there is no Remove then, only why.
struct RiverRemoveSheet: View {
    typealias W = RiverEdits.Words

    let spot: RiverSpot
    @Environment(\.dismiss) private var dismiss
    @StateObject private var edit = RiverRelayEdit()

    private var saving: Bool { edit.phase == .saving }
    /// Kept while saving, so the words don't change under the button.
    @State private var removal: RiverEdits.Removal?

    var body: some View {
        NavigationStack {
            Form {
                if let removal {
                    Section {
                        switch removal {
                        case .ask(let body):
                            Text(body).fixedSize(horizontal: false, vertical: true)
                            Button(RiverAction.remove.title, role: .destructive) { remove() }
                                .disabled(edit.phase != .ready || edit.question != nil)
                        case .refused(let why):
                            Text(why).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(.appBody)
                }
                RiverEditStatus(edit: edit) { remove(confirmed: true) }
            }
            .groupedFormStyleCompat()
            .navigationTitle(W.remove(spot.name))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(asks ? "Cancel" : "Close") { dismiss() }.disabled(saving)
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .onAppear { edit.look() }
        .onChange(of: edit.phase) { _, phase in
            guard phase == .ready, let state = edit.state else { return }
            removal = RiverEdits.removal(of: spot, from: state, ownRelay: edit.ownRelay, ownInboxes: edit.ownInboxes)
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 420, idealWidth: 440, minHeight: 220, idealHeight: 260)
        #endif
    }

    private var asks: Bool {
        if case .refused? = removal { return false }
        return true
    }

    private func remove(confirmed: Bool = false) {
        edit.save(confirmed: confirmed, { RiverEdits.removing(spot.url, from: $0) }) {
            ActionToastManager.shared.show(icon: "checkmark.circle.fill", message: W.removed(spot.name))
            dismiss()
        }
    }
}
