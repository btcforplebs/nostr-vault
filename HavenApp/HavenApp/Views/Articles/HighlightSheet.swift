import SwiftUI

/// The paragraph a highlight starts from; the sheet lets the reader trim it.
struct HighlightDraft: Identifiable {
    let id = UUID()
    let context: String
}

/// Edit the highlighted passage down to the part that matters and optionally
/// add a thought, which makes it a quote highlight.
struct HighlightSheet: View {
    let draft: HighlightDraft
    /// Publishes the passage and comment: nil once it is on its way, else why not.
    /// The sheet stays open with both until then, so a failed signing loses nothing.
    let onPublish: (String, String) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var passage = ""
    @State private var comment = ""
    @State private var publishing = false
    @State private var failure: String?

    private var canPublish: Bool { !passage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $passage)
                        .font(.appSystem(size: 16))
                        .frame(minHeight: 140)
                } header: {
                    Text("Highlight")
                } footer: {
                    Text("Delete what you don't want to keep.")
                }
                Section("Your thoughts (optional)") {
                    TextField("Add a comment", text: $comment, axis: .vertical)
                        .lineLimit(2...5)
                }
                if let failure {
                    Section { Label(failure, systemImage: "exclamationmark.circle.fill").foregroundColor(.red) }
                }
            }
            .disabled(publishing)
            .interactiveDismissDisabled(publishing)
            .navigationTitle("Highlight")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(publishing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if publishing {
                        ProgressView()
                    } else {
                        Button("Publish", action: publish).disabled(!canPublish)
                    }
                }
            }
        }
        .onAppear { if passage.isEmpty { passage = draft.context } }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 380)
        #endif
    }

    private func publish() {
        publishing = true
        failure = nil
        Task {
            failure = await onPublish(passage, comment)
            publishing = false
            if failure == nil { dismiss() }
        }
    }
}
