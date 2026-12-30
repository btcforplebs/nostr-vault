import SwiftUI

/// The river's + and a card's Add: an address, which of your three lists it
/// goes in, and Add, which saves and publishes as My Relays does.
struct RiverAddSheet: View {
    typealias W = RiverEdits.Words

    @EnvironmentObject private var configService: ConfigService
    @Environment(\.dismiss) private var dismiss
    @StateObject private var edit = RiverRelayEdit()
    @State private var address: String
    @State private var on: Set<RelayMatrix.Job> = [.read, .write]
    /// Why what was typed can't be added, once Add was tapped.
    @State private var problem: String?
    @FocusState private var typing: Bool
    private let filled: Bool

    /// `address`: the card's relay; empty from the +.
    init(address: String = "") {
        _address = State(initialValue: address)
        filled = !address.isEmpty
    }

    private var saving: Bool { edit.phase == .saving }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(W.placeholder, text: $address)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .autocorrectionDisabled(true)
                        .focused($typing)
                        .submitLabel(.done)
                        .accessibilityLabel(Text("Relay address"))
                }
                // Right under the address: in the half-height sheet the end is out of view.
                RiverEditStatus(edit: edit, problem: problem) { add(confirmed: true) }
                Section {
                    ForEach(RiverEdits.jobs) { job in
                        Toggle(isOn: Binding(get: { on.contains(job) }, set: { set(job, $0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(W.title(job)).font(.appBody)
                                Text(W.detail(job)).font(.appCaption).foregroundColor(.secondary)
                            }
                        }
                        .tint(.havenPurple)
                    }
                } footer: {
                    Text(W.footer)
                }
            }
            .groupedFormStyleCompat()
            .disabled(saving)
            .navigationTitle(W.add)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(RiverAction.add.title) { add() }
                        .disabled(edit.phase != .ready || edit.question != nil
                                  || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .onChange(of: address) { _, _ in changed() }
        .onAppear {
            edit.look()
            if !filled { typing = true }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 420, idealWidth: 460, minHeight: 380, idealHeight: 420)
        #endif
    }

    private func set(_ job: RelayMatrix.Job, _ isOn: Bool) {
        if isOn { on.insert(job) } else { on.remove(job) }
        changed()
    }

    private func changed() {
        problem = nil
        edit.forgetAnswer()
    }

    private func add(confirmed: Bool = false) {
        guard let state = edit.state else { return }
        typing = false
        switch RiverEdits.typed(address, in: state, pinned: edit.pinned, blocked: configService.config.blockedRelays) {
        case .refused(let why):
            problem = why
        case .relay(let url):
            guard !on.isEmpty else { problem = W.noneOn; return }
            problem = nil
            edit.save(confirmed: confirmed, { RiverEdits.adding(url, jobs: on, to: $0) }) {
                ActionToastManager.shared.show(icon: "checkmark.circle.fill", message: W.added(RelayMatrix.label(RelayMatrix.key(url))))
                dismiss()
            }
        }
    }
}

/// Where a change is: checking, saving, refused, or My Relays' question for
/// an account with no list anywhere. Read out as it changes.
struct RiverEditStatus: View {
    typealias W = RiverEdits.Words

    @ObservedObject var edit: RiverRelayEdit
    var problem: String?
    let publish: () -> Void

    var body: some View {
        if let line = problem ?? edit.refused {
            Section { warning(line) }
        }
        if let question = edit.question {
            Section {
                Text(question).font(.appBody.weight(.semibold))
                Button(RelaysPageLogic.Words.publish, action: publish).foregroundColor(.accentText)
            }
            .onAppear { say(question) }
        }
        switch edit.phase {
        case .checking: Section { busy(W.checking) }
        case .saving: Section { busy(W.saving) }
        case .unchecked:
            Section {
                warning(W.unchecked)
                Button(W.checkAgain) { edit.look() }.foregroundColor(.accentText)
            }
        case .ready: EmptyView()
        }
    }

    private func warning(_ line: String) -> some View {
        Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
        }
        .font(.appBody)
        .onAppear { say(line) }
        .onChange(of: line) { _, line in say(line) }
    }

    private func busy(_ line: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(line).font(.appBody).foregroundColor(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func say(_ line: String) { AccessibilityNotification.Announcement(line).post() }
}
