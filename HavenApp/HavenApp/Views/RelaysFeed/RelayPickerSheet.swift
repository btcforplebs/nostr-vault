import SwiftUI

/// Which relays the Relays feed reads (plan §2b): the account's own relays,
/// relays pasted on this device, and a field to paste another. Up to 10.
/// Done saves and reloads the feed; Cancel keeps the old set.
/// Android twin: ui/screens/feed/relays/RelayPickerSheet.kt.
struct RelayPickerSheet: View {
    @ObservedObject var store: RelaysFeedStore
    @ObservedObject var model: RelaysFeedModel
    let onDone: () -> Void

    @State private var draft = RelaysFeedSelection()
    @State private var pasted = ""
    @State private var pasteError: String?
    @State private var loaded = false
    @Environment(\.dismiss) private var dismiss

    private var own: [(url: String, read: Bool, write: Bool)] { store.ownRelays }
    private var full: Bool { draft.selected.count >= RelaysFeedSelection.maxSelected }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if own.isEmpty {
                        Text("Your relay list is empty. Paste a relay below.")
                            .foregroundColor(.secondary)
                    }
                    ForEach(own, id: \.url) { relay in
                        row(relay.url, roles: roles(read: relay.read, write: relay.write), forgettable: false)
                    }
                } header: {
                    Text("Your relays")
                }

                Section {
                    ForEach(draft.otherRelays(ownList: own.map(\.url)), id: \.self) { url in
                        row(url, roles: nil, forgettable: draft.extra.contains(url))
                    }
                    pasteField
                } header: {
                    Text("Other relays")
                } footer: {
                    Text(full ? "Up to 10 relays. Unpick one to pick another."
                              : "Posts from this feed go only to the relays picked here.")
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #endif
            .navigationTitle("Relays feed")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        // An address typed but not added yet counts; one that isn't a relay stays, with why.
                        if !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            add()
                            guard pasteError == nil else { return }
                        }
                        store.save(draft)
                        dismiss()
                        onDone()
                    }
                    .accessibilityIdentifier("relays.picker.done")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 480, idealHeight: 560)
        #endif
        .onAppear {
            guard !loaded else { return }
            loaded = true
            draft = store.selection
        }
    }

    private func roles(read: Bool, write: Bool) -> String {
        switch (read, write) {
        case (true, true): return "read and write"
        case (true, false): return "read"
        default: return "write"
        }
    }

    private func row(_ url: String, roles: String?, forgettable: Bool) -> some View {
        let picked = draft.selected.contains(url)
        let problem = picked ? model.status[url]?.label : nil
        let host = RelaysFeedSelection.host(url)
        return HStack(spacing: 12) {
            Button {
                if !draft.toggle(url) { announce("Up to 10 relays") }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                        .font(.appSystem(size: 20))
                        .foregroundColor(picked ? Color.accentText : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(host)
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let problem {
                            Text(problem).font(.appSystem(size: 12)).foregroundColor(.orange)
                        } else if let roles {
                            Text(roles).font(.appSystem(size: 12)).foregroundColor(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!picked && full)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text([host, roles, problem].compactMap { $0 }.joined(separator: ", ")))
            .accessibilityValue(Text(picked ? "selected" : "not selected"))
            .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)

            if forgettable {
                Button {
                    draft.forget(url)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Forget \(host)"))
            }
        }
    }

    private var pasteField: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TextField("wss://relay.example.com", text: $pasted)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .onSubmit(add)
                    .accessibilityLabel(Text("Relay address"))
                    .accessibilityIdentifier("relays.picker.paste")
                Button("Add", action: add)
                    .disabled(pasted.trimmingCharacters(in: .whitespaces).isEmpty)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("relays.picker.add")
            }
            if let pasteError {
                Text(pasteError).font(.appSystem(size: 12)).foregroundColor(.red)
            }
        }
    }

    private func add() {
        let wasFull = full
        guard let url = draft.addPasted(pasted) else {
            pasteError = "That isn't a relay address"
            announce("That isn't a relay address")
            return
        }
        pasteError = nil
        pasted = ""
        if wasFull && !draft.selected.contains(url) { announce("Added. Up to 10 relays are picked.") }
    }

    private func announce(_ text: String) {
        #if os(iOS)
        UIAccessibility.post(notification: .announcement, argument: text)
        #else
        if let window = NSApp.keyWindow {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        #endif
    }
}
