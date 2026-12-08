import SwiftUI

/// A relay's detail: every job as a labelled switch (easier for VoiceOver
/// and small tap targets than the grid's dots), its speed, and what uses it.
struct RelayDetailView: View {
    let url: String
    let jobs: () -> Set<RelayMatrix.Job>
    let result: RelayProbe.Result?
    let set: (RelayMatrix.Job, Bool) -> Void
    let block: () -> Void
    let remove: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var current: Set<RelayMatrix.Job> = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        Circle().fill(RelayMatrixView.healthColor(result)).frame(width: 10, height: 10)
                        Text(url).font(.appCaption).foregroundColor(.secondary).textSelection(.enabled)
                    }
                    if case .answered(let ms) = result {
                        LabeledContent("Speed from this device", value: "\(ms) ms")
                    } else if case .unreachable(let why) = result {
                        LabeledContent("Speed from this device", value: "Not answering")
                        LabeledContent("Why", value: why)
                    }
                }
                Section {
                    ForEach(RelayMatrix.Job.columns) { toggle($0) }
                }
                Section {
                    ForEach(RelayMatrix.Job.advanced) { toggle($0) }
                    if RelayMatrix.isPublicRelay(HavenConfig.normalizedRelayURL(url)) {
                        Button {
                            block()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Never Connect").font(.appBody).foregroundColor(.red)
                                Text("Remove it and block it everywhere in the app")
                                    .font(.appCaption).foregroundColor(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Advanced")
                } footer: {
                    Text("My posts without Mentions: your posts go here, but replies to you won't.")
                }
                Section {
                    LabeledContent("Used by", value: usedBy)
                }
                Section {
                    Button("Remove Relay", role: .destructive) { remove() }
                        .frame(maxWidth: .infinity)
                }
            }
            .groupedFormStyleCompat()
            .navigationTitle(RelayMatrix.label(url))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { current = jobs() }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }

    private func toggle(_ job: RelayMatrix.Job) -> some View {
        Toggle(isOn: Binding(
            get: { current.contains(job) },
            set: { on in
                set(job, on)
                current = jobs()
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).font(.appBody)
                Text(job.detail).font(.appCaption).foregroundColor(.secondary)
            }
        }
        .tint(.havenPurple)
    }

    private var usedBy: String {
        var features: [String] = []
        if current.contains(.read) { features += ["Feed", "Profiles", "Threads", "Zaps", "Polls", "Live", "Relays feed"] }
        if current.contains(.write) { features += ["Your posts", "Reactions"] }
        if current.contains(.dms) { features.append("Messages") }
        if current.contains(.search) { features.append("Search") }
        if current.contains(.importing) { features.append("Import") }
        return features.isEmpty ? "Nothing" : features.joined(separator: ", ")
    }
}
